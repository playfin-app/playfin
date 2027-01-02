import SwiftUI
import XCTest
@testable import Playfin

/// A title deleted from the server, with a fake one (the real one: `LiveLibraryTests`).
@MainActor
final class DeletionTests: AppTestCase {
    private func episode(_ id: String, of series: String) -> Movie {
        var item = makeItem(id: id, type: "Episode")
        item.seriesId = series
        return item
    }

    /// A server that lets everything be deleted but "kept".
    private func start() async throws -> AppModel {
        let (model, _) = try await connectedModel { line in
            if line.hasPrefix("DELETE") { return line.contains("kept") ? (401, "") : (204, "") }
            guard line.contains("/Items?"), let id = line.firstMatch(of: /[?&]ids=([a-z0-9]+)/)?.1 else { return nil }
            let kind = id == "show" ? "Series" : "Movie"
            return id == "gone" ? nil : (200, #"{"Items":[{"Id":"\#(id)","Name":"x","Type":"\#(kind)","CanDelete":\#(id != "kept")}]}"#)
        }
        return model
    }

    func testADeletedSeriesLeavesEveryList() async throws {
        let model = try await start()
        let (show, film) = (makeItem(id: "show", type: "Series"), makeItem(id: "film", type: "Movie"))
        let (one, two) = (episode("e1", of: "show"), episode("e2", of: "show"))
        model.remember([show, film, one, two])
        (model.resume, model.nextUp, model.latest) = ([one, film], [two], [show, film])
        (model.favorites, model.movies, model.libraryItems) = ([show], [film], [show, film])
        model.latestByLibrary = [AppModel.LibraryLatest(library: model.libraries.first ?? UserView(id: "l", name: "l", collectionType: nil, primaryBlurHash: nil),
                                                        items: [show])]
        model.savedFeaturedChoice = AppModel.FeaturedChoice(ids: ["show", "film"], chosenAt: Date())
        defer { model.savedFeaturedChoice = nil }
        let lists = model.listsRevision
        let isAllowed = await model.canDelete("show")
        XCTAssertTrue(isAllowed)
        let failure = await model.deleteFromServer(show)
        XCTAssertNil(failure)
        XCTAssertEqual(model.resume.map(\.id), ["film"])
        XCTAssertEqual(model.latest.map(\.id), ["film"])
        XCTAssertEqual(model.libraryItems.map(\.id), ["film"])
        XCTAssertTrue(model.nextUp.isEmpty && model.favorites.isEmpty && model.latestByLibrary.isEmpty)
        XCTAssertEqual(model.movies.map(\.id), ["film"])
        XCTAssertEqual(model.deletedIds, ["show", "e1", "e2"], "the pages that are open forget the episodes too")
        XCTAssertEqual(model.savedFeaturedChoice?.ids, ["film"], "the banner would show it again")
        XCTAssertGreaterThan(model.listsRevision, lists, "the playlists that held it are read again")
    }

    /// Its place, kept on this Mac, would bring it back in "Continue watching".
    func testADeletedBookIsNoLongerInProgress() async throws {
        let model = try await start()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("jn-places-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        model.bookPlaces.open(profile: "me", in: folder)
        var book = makeItem(id: "book", type: "AudioBook")
        book.runTimeTicks = ticks(3600)
        model.remember([book])
        model.bookPlaces.reached(ticks(120), in: book, wasWatched: false)
        model.setHome(Home(resume: [], nextUp: [], latest: []))
        XCTAssertEqual(model.resume.map(\.id), ["book"])
        let failure = await model.deleteFromServer(book)
        XCTAssertNil(failure)
        model.setHome(Home(resume: [], nextUp: [], latest: []))
        XCTAssertTrue(model.resume.isEmpty)
    }

    /// Also the page of an episode under that of its series, and that of an album opened as "the artist of".
    func testThePagesOfWhatIsDeleted() {
        let routes: [Route] = [.movie("e1"), .artist(ofItem: "e1"), .movie("film"), .person(id: "e1", name: ""), .requestable(id: 1, kind: .movie, name: "e1")]
        XCTAssertEqual(routes.map { OpenedPage(route: $0).isOf(anyOf: ["show", "e1"]) }, [true, true, false, false, false])
    }

    /// A page opened without the server gets its button once it is back.
    func testTheRightIsAskedAgainOnceTheServerIsBack() async throws {
        let model = try await start()
        model.isServerUnreachable = true
        var isAllowed = false
        let page = Color.clear.deletionRight(of: "film", Binding(get: { isAllowed }, set: { isAllowed = $0 })).environment(model)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 50, height: 50), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: page)
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(isAllowed)
        model.isServerUnreachable = false
        await waitUntil { isAllowed }
        XCTAssertTrue(isAllowed)
    }

    func testWhatIsNotDeletedStays() async throws {
        let model = try await start()
        let (kept, gone) = (makeItem(id: "kept", type: "Movie"), makeItem(id: "gone", type: "Movie"))
        model.remember([kept, gone])
        model.resume = [kept, gone]
        let isAllowed = await model.canDelete("kept")
        XCTAssertFalse(isAllowed, "no button")
        let refusal = await model.deleteFromServer(kept)
        XCTAssertEqual(refusal, tr("You are not allowed to delete this title from the server."))
        XCTAssertEqual(model.resume.count, 2)
        XCTAssertTrue(model.deletedIds.isEmpty, "its page stays")
        XCTAssertTrue(model.isSessionReady, "a refusal is not the end of the session")

        // Being played: its file must not go away under the player.
        model.playback = Playback(movie: episode("e1", of: "show"), url: "", httpHeader: "", startSeconds: 0, subtitles: [])
        let playing = await model.deleteFromServer(makeItem(id: "show", type: "Series"))
        XCTAssertNotNil(playing)
        XCTAssertTrue(model.deletedIds.isEmpty)
        model.playback = nil

        // Deleted from somewhere else meanwhile: this is what was wanted.
        let already = await model.deleteFromServer(gone)
        XCTAssertNil(already)
        XCTAssertEqual(model.resume.map(\.id), ["kept"])
        XCTAssertEqual(model.deletedIds, ["gone"])
    }

    func testTheWarning() {
        let film = DeletionText.warning(for: makeItem(type: "Movie"), isDownloaded: false)
        let series = DeletionText.warning(for: makeItem(type: "Series"), isDownloaded: true)
        XCTAssertTrue(film.contains(tr("This cannot be undone.")) && series.contains(tr("This cannot be undone.")))
        XCTAssertTrue(series.contains(tr("The copy downloaded on this Mac stays.")))
        XCTAssertFalse(film.contains(tr("The copy downloaded on this Mac stays.")))
        XCTAssertNotEqual(film, series)
    }
}
