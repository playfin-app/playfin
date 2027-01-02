import SwiftUI
import Network
import os
import XCTest
@testable import Playfin

/// Search, online and offline.
final class SearchTests: AppTestCase {
    func testSearchResultsAreGroupedByTypeInAFixedOrder() {
        func item(_ id: String, _ type: String?) -> Movie {
            var m = tinyMovie(id, name: id)
            m.itemType = type
            return m
        }
        let sections = SearchGrouping.sections(from: [
            item("a", "AudioBook"), item("m", "Movie"), item("s", "Series"), item("e", "Episode"),
            item("t", "MusicAlbum"), item("x", "Photo")
        ])
        XCTAssertEqual(sections.map(\.title), ["Movies", "Series", "Episodes", "Audiobooks", "Music", "Other"])
        XCTAssertEqual(sections.first { $0.title == "Audiobooks" }?.items.map(\.id), ["a"])
        XCTAssertTrue(SearchGrouping.sections(from: []).isEmpty)
    }

    func testOfflineSearchFallsBackToSavedMoviesByTitleGenreOrSummary() {
        let items = [
            tinyMovie("1", name: "Café Society", genres: ["Comedy"]),
            tinyMovie("2", name: "Other", genres: ["Drama"], overview: "a sad cafe story"),
            tinyMovie("3", name: "Nothing", genres: ["Drama"])
        ]
        XCTAssertEqual(MovieSearch.titleMatches(in: items, query: "cafe").map(\.id), ["1", "2"])
        XCTAssertTrue(MovieSearch.titleMatches(in: items, query: "  ").isEmpty)
    }

    func testOfflineSearchTakesTheYear() {
        var (old, new) = (tinyMovie("old", name: "Dune"), tinyMovie("new", name: "Dune"))
        (old.productionYear, new.productionYear) = (1984, 2021)
        XCTAssertEqual(MovieSearch.titleMatches(in: [old, new], query: "dune 2021").map(\.id), ["new"])
        XCTAssertEqual(MovieSearch.titleMatches(in: [old, new], query: "Dune (1984)").map(\.id), ["old"])
        XCTAssertEqual(MovieSearch.titleMatches(in: [tinyMovie("1917", name: "1917")], query: "1917").map(\.id), ["1917"])
    }

    /// One fake server plays Jellyfin and the request server. `library`: answer of a library, by its identifier ("" for the lists).
    private struct Fake {
        var library: [String: String] = [:]
        var libraryAnswer = 200
        var outside = "[]"
        var lines: [String] = []
    }

    /// `gate`: each search in the library stops there.
    @MainActor
    private func start(gate: AsyncLatch? = nil) async throws -> (AppModel, OSAllocatedUnfairLock<Fake>) {
        let state = OSAllocatedUnfairLock(initialState: Fake())
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: " HTTP/").first ?? ""
            if let gate, line.contains("searchTerm=") { gate.requestReceived() }
            return state.withLock { state in
                state.lines.append(line)
                if line.hasPrefix("GET /api/v1/search") { return (200, #"{"results":\#(state.outside)}"#) }
                if line.contains("searchTerm=") {
                    let id = line.components(separatedBy: "parentId=").dropFirst().first?.components(separatedBy: "&").first ?? ""
                    return (state.libraryAnswer, #"{"Items":[\#(state.library[id] ?? "")]}"#)
                }
                if line.contains("ids=future") { return (200, #"{"Items":[{"Id":"future","Name":"Back to the Future","Type":"Movie"}]}"#) }
                if line.contains("ids=") { return (200, #"{"Items":[]}"#) }
                return (200, #"{"version":"3.1.0"}"#)
            }
        }, cookie: "connect.sid=abc")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = makeLibraryModel(server: server, tempDir: dir)
        addTeardownBlock { @MainActor in
            _ = model.requests.disconnect()
            server.stop()
            try? FileManager.default.removeItem(at: dir)
        }
        model.requests.open(profile: "search-tests")
        _ = try await model.requests.connect(to: "http://127.0.0.1:\(server.port)", username: "a", password: "b")
        return (model, state)
    }

    /// The libraries of the server, in its order and with its names, then what belongs to none of them.
    @MainActor
    func testResultsAreThoseOfEachLibrary() async throws {
        let (model, state) = try await start()
        model.libraries.append(UserView(id: "lib-docs", name: "Films", collectionType: "movies", primaryBlurHash: nil))
        state.withLock {
            $0.library = [
                "lib-shows": #"{"Id":"e1","Name":"Pilot","Type":"Episode","SeriesName":"Alien"},{"Id":"s1","Name":"Alien","Type":"Series"}"#,
                "lib-movies": #"{"Id":"m1","Name":"Alien","Type":"Movie"}"#,
                "lib-docs": #"{"Id":"d1","Name":"Alien, the making","Type":"Movie"}"#,
                "": #"{"Id":"p1","Name":"Aliens","Type":"Playlist"},{"Id":"c1","Name":"Alien","Type":"BoxSet"}"#
            ]
        }
        guard case .results(let found) = await model.search("alien") else { return XCTFail("results expected") }
        XCTAssertEqual(found.map(\.title), ["Films", "Series", "Films", "Collections", "Playlists"], "nothing in the audiobooks")
        XCTAssertEqual(Set(found.map(\.id)).count, 5, "two libraries with the same name")
        XCTAssertEqual(found[1].posters.map(\.id), ["s1"])
        XCTAssertEqual(found[1].episodes.map(\.id), ["e1"])
        XCTAssertNotNil(model.movie(id: "d1"), "a result must be openable")
        XCTAssertEqual(SearchSection.count(59), "59")
        XCTAssertEqual(SearchSection.count(60), "60+", "there may be more")
    }

    /// The list read on the server replaces the one kept on this Mac while a search waits for its answers.
    @MainActor
    func testTheLibrariesChangeDuringASearch() async throws {
        let gate = AsyncLatch()
        let (model, state) = try await start(gate: gate)
        state.withLock {
            $0.library = ["lib-movies": #"{"Id":"m1","Name":"Alien","Type":"Movie"}"#, "": #"{"Id":"c1","Name":"Alien","Type":"BoxSet"}"#]
        }
        async let outcome = model.search("alien")
        try await gate.waitForRequest()
        model.libraries.insert(UserView(id: "new", name: "New", collectionType: "movies", primaryBlurHash: nil), at: 0)
        gate.unblock()
        guard case .results(let found) = await outcome else { return XCTFail("results expected") }
        XCTAssertEqual(found.map(\.title), ["Films", "Collections"])
        XCTAssertEqual(found.map { $0.items.map(\.id) }, [["m1"], ["c1"]])
    }

    /// Something else was typed, or the page closed: a late answer changes nothing.
    @MainActor
    func testAnAbandonedSearchChangesNothing() async throws {
        let gate = AsyncLatch()
        let (model, state) = try await start(gate: gate)
        state.withLock { $0.library = ["lib-movies": #"{"Id":"m1","Name":"Alien","Type":"Movie"}"#] }
        let results = SearchResults()
        let search = Task { await results.searchLibrary("alien", in: model, delay: .zero) }
        try await gate.waitForRequest()
        search.cancel()
        gate.unblock()
        await search.value
        XCTAssertTrue(results.sections.isEmpty)
        XCTAssertFalse(results.hasNothing)
        XCTAssertNil(results.problem)
    }

    /// What is not in the library is never more than a click away, and comes alone when there is nothing else.
    @MainActor
    func testWhatCanBeAddedIsApart() async throws {
        let (model, state) = try await start()
        state.withLock {
            $0.library = ["lib-movies": #"{"Id":"m1","Name":"Dune","Type":"Movie","ProductionYear":2021}"#]
            $0.outside = #"[{"id":1,"mediaType":"movie","title":"DUNE","releaseDate":"2021-09-15"},"#
                + #"{"id":2,"mediaType":"movie","title":"Dune","releaseDate":"1984-12-14"},"#
                + #"{"id":3,"mediaType":"movie","title":"Known","mediaInfo":{"status":5}},"#
                + #"{"id":4,"mediaType":"tv","name":"Dune","firstAirDate":"2021-01-01","mediaInfo":{"status":4}}]"#
        }
        let results = SearchResults()
        await results.searchLibrary("dune", in: model, delay: .zero)
        await results.searchOutside("dune", in: model, delay: .zero)
        XCTAssertEqual(results.toAdd(model.requests).map(\.id), [2, 4], "neither what the library has, even unknown to the request server")
        XCTAssertEqual(results.scope(canAdd: true), .all)
        results.chosen = .toAdd
        XCTAssertEqual(results.scope(canAdd: true), .toAdd)
        XCTAssertEqual(results.scope(canAdd: false), .all, "no request server any more")
        results.chosen = .section("lib-movies")
        XCTAssertEqual(results.scope(canAdd: true), .section("lib-movies"))

        // Deleted from the server meanwhile.
        results.forget(["m1"])
        XCTAssertTrue(results.sections.isEmpty)
        XCTAssertEqual(results.scope(canAdd: true), .toAdd, "nothing in the library")
        XCTAssertEqual(results.scope(canAdd: false), .all)
        XCTAssertEqual(results.toAdd(model.requests).map(\.id), [1, 2, 4])

        // The field is emptied: as at first.
        results.chosen = .toAdd
        await results.searchLibrary("", in: model, delay: .zero)
        await results.searchOutside("", in: model, delay: .zero)
        XCTAssertEqual(results.scope(canAdd: true), .all)
        XCTAssertTrue(results.toAdd(model.requests).isEmpty)
    }

    /// The library only knows the names that it shows.
    @MainActor
    func testAFilmOfTheLibraryIsFoundByAnotherName() async throws {
        let (model, state) = try await start()
        let owned = #"{"id":1,"mediaType":"movie","title":"Retour vers le futur","mediaInfo":{"status":5,"jellyfinMediaId":"future"}},"#
            + #"{"id":2,"mediaType":"movie","title":"Retour vers le futur 2","mediaInfo":{"status":5,"jellyfinMediaId":"gone"}}"#
        let other = #"{"id":3,"mediaType":"movie","title":"Retour"}"#
        state.withLock { $0.outside = "[\(owned),\(other)]" }
        let results = SearchResults()
        // In any order.
        await results.searchOutside("retour", in: model, delay: .zero)
        XCTAssertTrue(results.sections.isEmpty, "the library has not answered yet")
        await results.searchLibrary("retour", in: model, delay: .zero)
        XCTAssertEqual(results.sections.map { $0.items.map(\.id) }, [["future"]], "not the one that is gone")
        XCTAssertEqual(results.scope(canAdd: true), .all)
        XCTAssertEqual(results.toAdd(model.requests).map(\.id), [3])

        // The same for a series of which seasons are missing: it is there, and can be completed.
        state.withLock { $0.outside = #"[{"id":4,"mediaType":"tv","name":"Le futur","mediaInfo":{"status":4,"jellyfinMediaId":"future"}}]"# }
        await results.searchLibrary("le futur", in: model, delay: .zero)
        await results.searchOutside("le futur", in: model, delay: .zero)
        XCTAssertEqual(results.sections.map { $0.items.map(\.id) }, [["future"]])
        XCTAssertEqual(results.toAdd(model.requests).map(\.id), [4])

        // The best result is not in the library: this is what was looked for.
        state.withLock { $0.outside = "[\(other),\(owned)]" }
        await results.searchLibrary("retou", in: model, delay: .zero)
        await results.searchOutside("retou", in: model, delay: .zero)
        XCTAssertTrue(results.sections.isEmpty)
        XCTAssertEqual(results.scope(canAdd: true), .toAdd)

        // Without this server any more, what it said is forgotten.
        state.withLock { $0.outside = "[\(owned)]" }
        await results.searchOutside("retour", in: model, delay: .zero)
        _ = model.requests.disconnect()
        await results.searchOutside("retour", in: model, delay: .zero)
        await results.searchLibrary("retour", in: model, delay: .zero)
        XCTAssertTrue(results.sections.isEmpty)
    }

    /// An expired session must not hide the library, and the other way round.
    @MainActor
    func testOneHalfDoesWithoutTheOther() async throws {
        let (model, state) = try await start()
        state.withLock { $0.outside = #"[{"id":2,"mediaType":"movie","title":"Dune"}]"# }
        let results = SearchResults()
        model.isServerUnreachable = true
        model.movies = [tinyMovie("m9", name: "Other")]
        await results.searchLibrary("dune", in: model, delay: .zero)
        await results.searchOutside("dune", in: model, delay: .zero)
        XCTAssertTrue(results.isLocalFallback)
        XCTAssertEqual(results.scope(canAdd: true), .all, "the library may have it: nobody knows")
        XCTAssertTrue(results.hasLibraryPage, "a way back from what can be added")
        XCTAssertEqual(results.toAdd(model.requests).map(\.id), [2])

        model.isServerUnreachable = false
        state.withLock { $0.libraryAnswer = 500 }
        await results.searchLibrary("dune", in: model, delay: .zero)
        XCTAssertNotNil(results.problem)
        XCTAssertTrue(results.sections.isEmpty)
        XCTAssertTrue(results.hasLibraryPage, "to try again")
        XCTAssertEqual(results.scope(canAdd: true), .all)

        state.withLock { $0.libraryAnswer = 200 }
        await results.searchLibrary("nothing", in: model, delay: .zero)
        XCTAssertFalse(results.hasLibraryPage, "nothing to see there")
        state.withLock { ($0.outside, $0.library) = ("broken", ["lib-movies": #"{"Id":"m1","Name":"Dune","Type":"Movie"}"#]) }
        await results.searchLibrary("dune", in: model, delay: .zero)
        await results.searchOutside("dune", in: model, delay: .zero)
        XCTAssertEqual(results.sections.map(\.title), ["Films"])
        XCTAssertNotNil(results.outsideProblem)
        XCTAssertNil(results.problem)
    }

    /// The light of the page: lively, and none for a picture in black and white.
    func testTheMainColourOfAPicture() throws {
        func picture(_ colour: NSColor) -> NSImage {
            NSImage(size: NSSize(width: 20, height: 30), flipped: false) { rect in
                colour.setFill()
                rect.fill()
                return true
            }
        }
        let red = try XCTUnwrap(picture(NSColor(srgbRed: 0.5, green: 0.3, blue: 0.3, alpha: 1)).mainColour)
        XCTAssertTrue(red.hueComponent < 0.05 || red.hueComponent > 0.95, "\(red)")
        XCTAssertGreaterThan(red.saturationComponent, 0.5)
        XCTAssertNil(picture(.darkGray).mainColour)
    }

    @MainActor
    func testSearchAsksTheServerAcrossLibrariesAndFallsBackWhenOffline() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let server = try await MockHttpServer.start(handler: { request in
            lines.withLock { $0.append(request.components(separatedBy: "\r\n").first ?? "") }
            return (200, request.contains("lib-books") ? #"{"Items":[{"Id":"b1","Name":"Livre Alien","Type":"AudioBook"}]}"# : #"{"Items":[]}"#)
        })
        defer { server.stop() }
        let model = makeLibraryModel(server: server, tempDir: tempDir)

        guard case .results(let found) = await model.search("alien") else { return XCTFail("results expected") }
        XCTAssertEqual(found.map(\.title), ["Audiobooks"])
        XCTAssertEqual(found.flatMap(\.items).map(\.id), ["b1"])
        XCTAssertNotNil(model.movie(id: "b1"), "a result must be openable")
        XCTAssertEqual(lines.withLock { $0.filter { $0.contains("searchTerm=alien") }.count }, 4, "three libraries, and the lists")

        // Server marked unreachable: no request, saved movies.
        model.isServerUnreachable = true
        model.movies = [tinyMovie("m1", name: "Alien")]
        let before = lines.withLock { $0.count }
        guard case .localOnly(let local) = await model.search("alien") else { return XCTFail("local fallback expected") }
        XCTAssertEqual(local.flatMap(\.items).map(\.id), ["m1"])
        XCTAssertEqual(lines.withLock { $0.count }, before)
    }
}
