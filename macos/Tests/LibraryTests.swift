import SwiftUI
import Network
import os
import XCTest
@testable import Playfin

/// Libraries: loading, cache, sorting, paging and grid content.
final class LibraryTests: AppTestCase {
    @MainActor
    func testFolderChildrenAreFetchedAtFirstLevelOnly() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-folder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let server = try await MockHttpServer.start(handler: { request in
            requests.withLock { $0.append(request.components(separatedBy: "\r\n").first ?? "") }
            return (200, #"{"Items":[{"Id":"b1","Name":"Livre 1","Type":"AudioBook"}],"TotalRecordCount":1}"#)
        })
        defer { server.stop() }

        let model = makeLibraryModel(server: server, tempDir: tempDir)
        let children = await model.children(of: "author-1")

        XCTAssertEqual(children.map(\.id), ["b1"])
        let line = try XCTUnwrap(requests.withLock { $0.first })
        XCTAssertTrue(line.contains("parentId=author-1") && line.contains("recursive=false"), line)
        XCTAssertFalse(line.contains("includeItemTypes"))
        XCTAssertEqual(model.movie(id: "b1")?.isAudio, true)
    }

    @MainActor
    func testLibraryRequestsAskForTheRightItemTypes() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let server = try await MockHttpServer.start(handler: { request in
            requests.withLock { $0.append(request.components(separatedBy: "\r\n").first ?? "") }
            return (200, #"{"Items":[],"TotalRecordCount":0}"#)
        })
        defer { server.stop() }

        let model = makeLibraryModel(server: server, tempDir: tempDir)
        await model.loadLibraryItems(libraryId: "lib-movies")
        await model.loadLibraryItems(libraryId: "lib-shows")
        await model.loadLibraryItems(libraryId: "lib-books")

        let lines = requests.withLock { $0 }
        let movies = try XCTUnwrap(lines.first { $0.contains("parentId=lib-movies") })
        let shows = try XCTUnwrap(lines.first { $0.contains("parentId=lib-shows") })
        let books = try XCTUnwrap(lines.first { $0.contains("parentId=lib-books") })

        // Movies and series: a precise type, in recursive search (never the episodes).
        XCTAssertTrue(movies.contains("includeItemTypes=Movie") && movies.contains("recursive=true"))
        XCTAssertTrue(shows.contains("includeItemTypes=Series") && shows.contains("recursive=true"))
        // Other library: first level only, to see the items that group the others.
        XCTAssertFalse(books.contains("includeItemTypes"))
        XCTAssertTrue(books.contains("recursive=false"))
    }

    /// B1: the first library shows its cache even when it is already "selected", and offline.
    @MainActor
    func testFirstLibraryShowsItsCacheWhenOffline() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Unreachable server (closed port).
        let session = SessionInfo(serverUrl: "http://127.0.0.1:9", serverId: "srv-off", userId: "user-off", accessToken: "t")
        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        await client.storeLibraryItems(parentId: "lib-movies", items: [tinyMovie("a", name: "Avatar"), tinyMovie("b", name: "Brazil")])

        let model = AppModel()
        model.client = client
        model.libraries = [UserView(id: "lib-movies", name: "Films", collectionType: "movies", primaryBlurHash: nil)]
        model.selectedLibraryId = "lib-movies" // as loadLibraries does for the first library

        await model.loadLibraryItems(libraryId: "lib-movies")
        XCTAssertEqual(model.libraryItems.map(\.id), ["a", "b"])
        XCTAssertNotNil(model.movie(id: "a"), "cached items must be openable")
    }

    /// B2 + P2: "Refresh" keeps the chosen sort, and a recent list is not downloaded again.
    @MainActor
    func testRefreshKeepsSortAndFreshListIsNotReloaded() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            requests.withLock { $0.append(line) }
            if line.contains("/UserViews") {
                return (200, #"{"Items":[{"Id":"lib-movies","Name":"Films","CollectionType":"movies"}],"TotalRecordCount":1}"#)
            }
            return (200, #"{"Items":[{"Id":"i-1","Name":"Film"}],"TotalRecordCount":1}"#)
        })
        defer { server.stop() }

        let model = makeLibraryModel(server: server, tempDir: tempDir)
        await model.loadLibraryItems(libraryId: "lib-movies", reset: true, sortBy: "DateCreated", sortOrder: "Descending")
        let afterFirst = requests.withLock { $0.filter { $0.contains("GET /Items?") && $0.contains("parentId=lib-movies") }.count }
        XCTAssertEqual(afterFirst, 1)

        // Back on the same list (same sort) shortly after: no extra request.
        await model.loadLibraryItems(libraryId: "lib-movies", reset: true, sortBy: "DateCreated", sortOrder: "Descending")
        XCTAssertEqual(requests.withLock { $0.filter { $0.contains("GET /Items?") && $0.contains("parentId=lib-movies") }.count }, 1)

        // Forced refresh: new request with the remembered sort, not the default one.
        await model.refresh()
        let libraryLines = requests.withLock { $0.filter { $0.contains("GET /Items?") && $0.contains("parentId=lib-movies") } }
        XCTAssertEqual(libraryLines.count, 2)
        XCTAssertTrue(libraryLines[1].contains("sortBy=DateCreated"), libraryLines[1])
    }

    /// Without a saved copy and without a server: an error message, not an "empty" library.
    @MainActor
    func testLibraryWithoutCopyAndWithoutServerReportsAnError() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let session = SessionInfo(serverUrl: "http://127.0.0.1:9", serverId: "srv-e", userId: "user-e", accessToken: "t")
        let model = AppModel()
        model.client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        model.libraries = [UserView(id: "lib-x", name: "X", collectionType: "movies", primaryBlurHash: nil)]

        await model.loadLibraryItems(libraryId: "lib-x")
        XCTAssertTrue(model.libraryItems.isEmpty)
        XCTAssertNotNil(model.libraryLoadError)
        XCTAssertFalse(model.isLoadingLibrary)

        // A new attempt clears the old error before reloading.
        await model.loadLibraryItems(libraryId: "lib-x", reset: true, force: true)
        XCTAssertNotNil(model.libraryLoadError)
    }

    @MainActor
    func testRememberKeepsCastAndIgnoresIdenticalItems() {
        let model = AppModel()
        let cast = [Person(id: "p1", name: "Ana", roleType: "Actor", role: nil)]
        model.remember([tinyMovie("m", name: "Film", people: cast)])
        // A list (without the cast) must not erase the detailed record already loaded.
        model.remember([tinyMovie("m", name: "Film")])
        XCTAssertEqual(model.movie(id: "m")?.people.count, 1)
        // Same actor name, different role: two distinct identifiers for SwiftUI.
        XCTAssertNotEqual(
            Person(id: nil, name: "Ana", roleType: nil, role: "A").castId,
            Person(id: nil, name: "Ana", roleType: nil, role: "B").castId
        )
    }

    func testGridContentIsFilteredSortedAndGroupedOnce() {
        let items = [
            tinyMovie("1", name: "Brazil", genres: ["Drama"]),
            tinyMovie("2", name: "Avatar", genres: ["Action", "Drama"], overview: "blue"),
            tinyMovie("3", name: "Alien", genres: ["Action"])
        ]
        let all = GridContentBuilder.build(items: items, query: GridQuery(localSort: .titleAsc))
        XCTAssertEqual(all.filtered.map(\.name), ["Alien", "Avatar", "Brazil"])
        XCTAssertEqual(all.sections.map(\.letter), ["A", "B"])
        XCTAssertEqual(all.activeLetters, ["A", "B"])
        // Digits first, as in the A–Z bar; the grid shows the same order as the list.
        let digits = GridContentBuilder.build(items: items + [tinyMovie("4", name: "1917")], query: GridQuery(localSort: .titleAsc))
        XCTAssertEqual(digits.sections.map(\.letter), ["#", "A", "B"])
        XCTAssertEqual(digits.sectioned.map(\.id), digits.filtered.map(\.id))
        // From Z to A: the same groups, the other way round.
        let reversed = GridContentBuilder.build(
            items: items + [tinyMovie("4", name: "1917")], query: GridQuery(localSort: .titleDesc, lettersDescending: true)
        )
        XCTAssertEqual(reversed.sections.map(\.letter), ["B", "A", "#"])
        XCTAssertEqual(reversed.sectioned.map(\.name), ["Brazil", "Avatar", "Alien", "1917"])
        XCTAssertEqual(all.genres.first { $0.genre == "Drama" }?.count, 2)

        let action = GridContentBuilder.build(items: items, query: GridQuery(genre: "Action"))
        XCTAssertEqual(action.filtered.map(\.id), ["2", "3"], "original order kept without local sort")

        let searched = GridContentBuilder.build(items: items, query: GridQuery(search: "blue"))
        XCTAssertEqual(searched.filtered.map(\.id), ["2"])
    }

    @MainActor
    func testWholeLibraryIsLoadedAndCached() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let total = 1200
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            let start = line.components(separatedBy: "startIndex=").dropFirst().first
                .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            let items = (start..<min(start + 500, total)).map { #"{"Id":"i-\#($0)","Name":"Film \#($0)"}"# }
            return (200, #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(total)}"#)
        })
        defer { server.stop() }

        let model = makeLibraryModel(server: server, tempDir: tempDir)
        await model.loadLibraryItems(libraryId: "lib-movies")

        XCTAssertEqual(model.libraryItems.count, total, "the whole library is loaded, not just the first page")
        XCTAssertEqual(model.libraryItems.last?.id, "i-1199")
        XCTAssertFalse(model.isLoadingLibrary)
        XCTAssertFalse(model.isLoadingMoreLibraryItems)

        // The complete list is kept on disk for an immediate display the next time.
        let cached = await try XCTUnwrap(model.client).cachedLibraryItems(parentId: "lib-movies")
        XCTAssertEqual(cached.count, total)
    }

    /// The saved copy stays whole while the server answers: it must never shrink to the first page (the grid jumped).
    @MainActor
    func testSavedCopyDoesNotShrinkWhileTheServerAnswers() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let total = 1200
        let secondPage = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            let start = line.components(separatedBy: "startIndex=").dropFirst().first
                .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            if start == 500 {
                secondPage.continuation.yield()
                _ = release.wait(timeout: .now() + 10)
            }
            let items = (start..<min(start + 500, total)).map { #"{"Id":"i-\#($0)","Name":"Film \#($0)"}"# }
            return (200, #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(total)}"#)
        })
        defer { server.stop() }

        let model = makeLibraryModel(server: server, tempDir: tempDir)
        let saved = (0..<900).map { tinyMovie("i-\($0)", name: "Film \($0)") }
        await model.client?.storeLibraryItems(parentId: "lib-movies", items: saved)

        let load = Task { await model.loadLibraryItems(libraryId: "lib-movies") }
        // The second page is asked for: the first one has been received and handled.
        for await _ in secondPage.stream { break }
        XCTAssertEqual(model.libraryItems.count, 900, "the saved copy, not the first page")
        release.signal()
        await load.value
        XCTAssertEqual(model.libraryItems.count, total)
    }

    @MainActor
    func testSlowResponseFromPreviousLibraryDoesNotOverwriteCurrentLibrary() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let server = try await MockHttpServer.start(handler: { request in
            if request.contains("parentId=lib-movies") {
                Thread.sleep(forTimeInterval: 0.6) // the movies answer late
                return (200, #"{"Items":[{"Id":"movie-1","Name":"A movie"}],"TotalRecordCount":1}"#)
            }
            return (200, #"{"Items":[{"Id":"show-1","Name":"A series"}],"TotalRecordCount":1}"#)
        })
        defer { server.stop() }

        let model = makeLibraryModel(server: server, tempDir: tempDir)
        let slowMovies = Task { await model.loadLibraryItems(libraryId: "lib-movies") }
        try await Task.sleep(nanoseconds: 150_000_000)
        await model.loadLibraryItems(libraryId: "lib-shows")
        await slowMovies.value

        XCTAssertEqual(model.selectedLibraryId, "lib-shows")
        XCTAssertEqual(model.libraryItems.map(\.id), ["show-1"])
        XCTAssertFalse(model.isLoadingLibrary)
    }
}

final class PosterGridTests: AppTestCase {
    /// 6 columns of 190 pt: rows of 285 + 24 pt, 22 pt apart.
    private func layout(_ count: Int, sections: [Int]? = nil, width: CGFloat = 6 * 190 + 5 * 18) -> PosterGridLayout {
        PosterGridLayout(width: width, columnRange: (168, 200), cardAspectRatio: 2.0 / 3.0, captionHeight: 24,
                         headerHeight: 38, itemCount: count, sections: sections)
    }

    func testEveryCardAndHeaderHasItsPlace() {
        let flat = layout(13)
        XCTAssertEqual(flat.columns, 6)
        XCTAssertEqual(flat.height, 3 * 309 + 2 * 22, accuracy: 0.01)
        XCTAssertEqual(flat.frame(ofItem: 7), CGRect(x: 208, y: 331, width: 190, height: 309))

        // 7 cards (two rows), then 1 under the next header.
        let letters = layout(8, sections: [7, 1])
        XCTAssertEqual(letters.frame(ofItem: 0).minY, 60, "under its header")
        XCTAssertEqual(letters.headerFrame(ofSection: 1).minY, 60 + 2 * 331, accuracy: 0.01)
        XCTAssertEqual(letters.frame(ofItem: 7).origin, CGPoint(x: 0, y: 60 + 2 * 331 + 60), "a new letter starts a new row")
        XCTAssertEqual(letters.height, letters.frame(ofItem: 7).maxY, accuracy: 0.01)
    }

    func testNothingBeforeTheWidthIsKnownOrWithoutItems() {
        XCTAssertEqual(layout(100, width: 0).items(near: CGRect(x: 0, y: 0, width: 0, height: 700)), 0..<0)
        XCTAssertEqual(layout(0).height, 0)
        XCTAssertEqual(layout(0, sections: []).items(near: CGRect(x: 0, y: 0, width: 1230, height: 700)), 0..<0)
    }

    /// Whatever the position: every card on screen exists, few others do, and they come in a few at a time.
    func testCardsOnScreenExistAndComeInGradually() {
        let sections = [62, 3, 1, 140, 7, 88]
        let grid = layout(sections.reduce(0, +), sections: sections)
        var previous = grid.items(near: CGRect(x: 0, y: 0, width: 1230, height: 700))
        for y in Swift.stride(from: CGFloat(0), through: grid.height - 700, by: 10) {
            let visible = CGRect(x: 0, y: y, width: 1230, height: 700)
            let mounted = grid.items(near: visible)
            let shown = (0..<301).filter { grid.frame(ofItem: $0).intersects(visible) }
            XCTAssertTrue(shown.allSatisfy(mounted.contains), "missing card at \(y)")
            XCTAssertLessThanOrEqual(mounted.count, 42)
            XCTAssertLessThanOrEqual(mounted.upperBound - previous.upperBound, 2, "a whole row at once at \(y)")
            previous = mounted
        }
        XCTAssertEqual(previous.upperBound, 301, "the last card is reached")
    }

    func testShelfCardsAreBuiltFromTheScreenOutwards() {
        // What the row (1200 pt wide) and the page (800 pt high) show, seen from a card.
        func place(x: CGFloat, cardX: CGFloat, cardY: CGFloat) -> ShelfCardPlace {
            ShelfCardPlace(x: x, row: CGRect(x: -cardX, y: 0, width: 1200, height: 300), page: CGRect(x: 0, y: -cardY, width: 1200, height: 800))
        }
        XCTAssertEqual(place(x: 400, cardX: 448, cardY: 500), .visible)
        XCTAssertEqual(place(x: 1400, cardX: 1448, cardY: 500), .near, "just after the right edge")
        XCTAssertEqual(place(x: 3000, cardX: 3048, cardY: 500), .far)
        XCTAssertEqual(place(x: 400, cardX: 448, cardY: 1000), .near, "just under the screen")
        XCTAssertEqual(place(x: 400, cardX: 448, cardY: 2000), .far)
        XCTAssertEqual(place(x: 0, cardX: 48, cardY: 5000), .visible, "the first card gives its height to the row")
        XCTAssertEqual(ShelfCardPlace(x: 900, row: nil, page: nil), .visible, "no scroll view")
    }

    func testPreloadingFollowsTheScroll() {
        XCTAssertEqual(PosterPreloader.positions(from: 0..<10, to: 0..<12, ahead: 3, count: 100), [12, 13, 14])
        XCTAssertEqual(PosterPreloader.positions(from: 80..<97, to: 82..<99, ahead: 3, count: 100), [99], "stops at the end")
        XCTAssertEqual(PosterPreloader.positions(from: 82..<99, to: 84..<100, ahead: 3, count: 100), [])
        XCTAssertEqual(PosterPreloader.positions(from: 10..<20, to: 2..<18, ahead: 3, count: 100), [1, 0], "going up")
    }
}

@MainActor
final class LibraryPreferencesTests: AppTestCase {
    func testSortAndFiltersAreRememberedPerLibrary() {
        XCTAssertEqual(LibraryPreferences.load(libraryId: "movies"), LibraryPreferences(), "title order by default")
        LibraryPreferences(sort: .dateAdded, watchFilter: .unwatched, genre: "Drama").save(libraryId: "movies")
        XCTAssertEqual(LibraryPreferences.load(libraryId: "movies"),
                       LibraryPreferences(sort: .dateAdded, watchFilter: .unwatched, genre: "Drama"))
        XCTAssertEqual(LibraryPreferences.load(libraryId: "series"), LibraryPreferences(), "each library has its own")

        LibraryPreferences(sort: .dateAdded, watchFilter: .unwatched, genre: nil).save(libraryId: "movies")
        XCTAssertNil(LibraryPreferences.load(libraryId: "movies").genre, "\"All genres\" is remembered too")
    }

    /// Every library is sorted into letters, even a small one.
    func testLetterSectionsFollowTheSortAndTheFilters() {
        XCTAssertTrue(LibraryPreferences.showsLetterSections(sort: .titleAsc, search: "", genre: nil))
        XCTAssertTrue(LibraryPreferences.showsLetterSections(sort: .titleDesc, search: "", genre: nil))
        XCTAssertFalse(LibraryPreferences.showsLetterSections(sort: .dateAdded, search: "", genre: nil))
        XCTAssertFalse(LibraryPreferences.showsLetterSections(sort: .titleAsc, search: "a", genre: nil))
        XCTAssertFalse(LibraryPreferences.showsLetterSections(sort: .titleAsc, search: "", genre: "Drama"))
    }
}

@MainActor
final class RequestLimitTests: AppTestCase {
    func testConcurrentMapKeepsTheOrderAndTheLimit() async {
        let running = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))
        let result = await Array(0..<40).concurrentMap(limit: 6) { value -> Int in
            running.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
            try? await Task.sleep(for: .milliseconds(value % 3 == 0 ? 8 : 2))
            running.withLock { $0.now -= 1 }
            return value * 2
        }
        XCTAssertEqual(result, (0..<40).map { $0 * 2 })
        XCTAssertLessThanOrEqual(running.withLock { $0.most }, 6)
        let none = await [Int]().concurrentMap(limit: 6) { $0 }
        XCTAssertEqual(none, [])
    }

    func testRequestGateLimitsWithoutLosingAnyone() async {
        let gate = RequestGate(limit: 3)
        let running = OSAllocatedUnfairLock(initialState: (now: 0, most: 0, done: 0))
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    await gate.run {
                        running.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
                        try? await Task.sleep(for: .milliseconds(3))
                        running.withLock { $0.now -= 1; $0.done += 1 }
                    }
                }
            }
        }
        XCTAssertEqual(running.withLock { $0.done }, 20)
        XCTAssertLessThanOrEqual(running.withLock { $0.most }, 3)
    }

    /// An artist without an image: one light request each, whatever the number of times its card appears.
    func testArtistCoversTakeOneRequestEach() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-cover-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let requests = OSAllocatedUnfairLock(initialState: [String]())
        let server = try await MockHttpServer.start(handler: { request in
            requests.withLock { $0.append(request.components(separatedBy: "\r\n").first ?? "") }
            return (200, #"{"Items":[{"Id":"album","Name":"Album","ImageTags":{"Primary":"cover"}}],"TotalRecordCount":1}"#)
        })
        defer { server.stop() }
        let model = AppModel()
        model.client = JellyfinClient.restore(
            info: SessionInfo(serverUrl: "http://127.0.0.1:\(server.port)", serverId: "srv", userId: "u", accessToken: "t"),
            cacheDir: tempDir.path)

        let artists = (0..<12).map { index -> Movie in
            var artist = tinyMovie("artist-\(index)", name: "Artist \(index)")
            artist.itemType = "MusicArtist"
            return artist
        }
        for artist in artists + artists { model.requestFallbackArtwork(for: artist) }
        XCTAssertLessThanOrEqual(model.fallbackArtworkWorkers, 3)

        let deadline = Date().addingTimeInterval(5)
        while model.fallbackArtwork.count < artists.count, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.fallbackArtwork.count, artists.count)
        XCTAssertEqual(model.fallbackArtwork["artist-3"]?.itemId, "album")
        XCTAssertEqual(requests.withLock { $0.count }, artists.count)
    }
}
