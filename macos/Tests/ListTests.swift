import os
import AppKit
import SwiftUI
import XCTest
@testable import Playfin

/// Playlists and collections.
final class ListTests: AppTestCase {
    private typealias Requests = OSAllocatedUnfairLock<[String]>

    @MainActor
    private func makeModel(_ answer: @escaping @Sendable (String) -> (Int, String)? = { _ in nil }) async throws -> (AppModel, Requests, () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-lists-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let requests = Requests(initialState: [])
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            requests.withLock { $0.append(line) }
            return answer(line) ?? (200, #"{"Items":[],"TotalRecordCount":0}"#)
        })
        return (makeLibraryModel(server: server, tempDir: tempDir), requests, {
            server.stop()
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    private func film(_ id: String) -> Movie { makeItem(id: id, type: "Movie") }
    private func song(_ id: String) -> Movie { makeItem(id: id, type: "Audio") }

    // MARK: Playback

    @MainActor
    func testTheVideosOfAListFollowOneAnother() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop() }
        var episode = makeItem(id: "ep", type: "Episode")
        episode.seriesId = "serie"
        model.playList([film("a"), episode, song("s"), film("b")], startingAt: 1)
        XCTAssertEqual(model.playback?.movie.id, "ep")
        XCTAssertEqual(model.previousEpisode?.id, "a")
        XCTAssertEqual(model.upNext?.id, "b", "the next video of the list, neither the song nor the next episode of the series")
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(model.upNext?.id, "b", "the episodes of the series do not arrive later to replace it")

        model.playbackFinished()
        XCTAssertEqual(model.playback?.movie.id, "b")
        XCTAssertTrue(model.goesOnAutomatically)
        XCTAssertNil(model.upNext, "end of the list")
        model.playbackFinished()
        XCTAssertEqual(model.playback?.movie.id, "b")

        // Refused (offline, not downloaded): the list being played stays as it is.
        model.isServerUnreachable = true
        model.play(film("other"))
        XCTAssertTrue(model.isPlayingVideoQueue)
        model.isServerUnreachable = false

        // A film played on its own afterwards does not go on with the old list.
        model.play(film("a"))
        XCTAssertFalse(model.isPlayingVideoQueue)
        XCTAssertNil(model.upNext)
    }

    @MainActor
    func testTheAutomaticPlaybackSettingAlsoCountsForAList() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop() }
        let setting = model.settings.values.autoPlayNext
        defer { model.settings.values.autoPlayNext = setting } // saved in a file that every test shares
        model.settings.values.autoPlayNext = false
        model.playList([film("a"), film("b")])
        model.playbackFinished()
        XCTAssertEqual(model.playback?.movie.id, "a")
        XCTAssertEqual(model.upNext?.id, "b", "the Next button still works")
    }

    @MainActor
    func testAListWithSongsPlaysInTheBottomBar() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop() }
        model.playList([song("s1"), film("a"), song("s2")], startingAt: 0)
        XCTAssertNil(model.playback)
        XCTAssertEqual(model.musicQueue.map(\.id), ["s1", "s2"])
    }

    @MainActor
    func testAnItemTwiceInAListDoesNotLoop() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop() }
        model.playList([film("a"), film("b"), film("a"), film("c")])
        XCTAssertEqual(model.videoQueue.map(\.id), ["a", "b", "c"])
        model.playList([])
        XCTAssertNotNil(model.offlineAlertMessage, "empty list: a clear message")
    }

    @MainActor
    func testShuffleKeepsEveryVideoOnce() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop() }
        let items = (0..<20).map { film("f\($0)") }
        model.playList(items, shuffle: true)
        XCTAssertEqual(model.videoQueue.first?.id, model.playback?.movie.id)
        XCTAssertEqual(Set(model.videoQueue.map(\.id)), Set(items.map(\.id)))
        XCTAssertEqual(model.videoQueue.count, 20)
    }

    /// Play button of a playlist card: from the first unwatched, in the order of the list.
    @MainActor
    func testPlayingAPlaylistCardFollowsItsOrder() async throws {
        let (model, _, stop) = try await makeModel { line in
            guard line.contains("/Playlists/p1/Items") else { return nil }
            return (200, #"""
            {"Items":[{"Id":"z","Name":"Z","Type":"Movie","PlaylistItemId":"1","UserData":{"Played":true}},
                      {"Id":"m","Name":"M","Type":"Movie","PlaylistItemId":"2"},{"Id":"a","Name":"A","Type":"Movie","PlaylistItemId":"3"}]}
            """#)
        }
        defer { stop() }
        model.play(makeItem(id: "p1", type: "Playlist"))
        for _ in 0..<200 where model.playback == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(model.playback?.movie.id, "m")
        XCTAssertEqual(model.previousEpisode?.id, "z")
        XCTAssertEqual(model.upNext?.id, "a")
    }

    // MARK: Changes

    @MainActor
    func testARefusedChangeSaysWhyAndKeepsTheSession() async throws {
        let (model, _, stop) = try await makeModel { line in
            if line.hasPrefix("DELETE /Items/") { return (401, "Unauthorized access") }
            if line.hasPrefix("GET"), line.contains("ids=p1") { return (200, #"{"Items":[{"Id":"p1","Name":"x","Type":"Playlist"}]}"#) }
            return line.hasPrefix("POST") ? (403, "") : nil
        }
        defer { stop() }
        let refused = await model.changeList(.playlist) { try await $0.addToPlaylist(playlistId: "p1", itemIds: ["a"]) }
        XCTAssertEqual(refused, "You are not allowed to change this playlist.")
        let deletion = await model.changeList(.playlist) { try await $0.deletePlaylist(playlistId: "p1") }
        XCTAssertEqual(deletion, "You are not allowed to change this playlist.")
        XCTAssertNotNil(model.client, "the 401 of a refused deletion is not an expired session")
        XCTAssertEqual(model.listsRevision, 0)
    }

    @MainActor
    func testTheFirstPlaylistMakesItsLibraryAppear() async throws {
        let (model, requests, stop) = try await makeModel { line in
            if line.hasPrefix("POST /Playlists ") { return (200, #"{"Id":"p1"}"#) }
            guard line.contains("/UserViews") else { return nil }
            return (200, #"{"Items":[{"Id":"lib-movies","Name":"Films","CollectionType":"movies"},{"Id":"lp","Name":"Playlists","CollectionType":"playlists"}]}"#)
        }
        defer { stop() }
        let failure = await model.changeList(.playlist) { _ = try await $0.createPlaylist(name: "Halloween", itemIds: ["a"]) }
        XCTAssertNil(failure)
        XCTAssertTrue(model.libraries.contains { $0.collectionType == "playlists" })
        XCTAssertEqual(model.listsRevision, 1)
        XCTAssertTrue(requests.withLock { $0.contains { $0.hasPrefix("POST /Playlists ") } })
    }

    @MainActor
    func testTheLastPlaylistTakesItsLibraryAway() async throws {
        let left = OSAllocatedUnfairLock(initialState: 2)
        let films = #"{"Id":"lib-movies","Name":"Films","CollectionType":"movies"}"#
        let (model, _, stop) = try await makeModel { line in
            if line.hasPrefix("GET"), line.contains("ids=p") { return (200, #"{"Items":[{"Id":"p1","Name":"x","Type":"Playlist"}]}"#) }
            if line.hasPrefix("DELETE /Items/") {
                left.withLock { $0 -= 1 }
                return (204, "")
            }
            guard line.contains("/UserViews") else { return nil }
            let playlists = left.withLock { $0 } > 0 ? #",{"Id":"lp","Name":"Playlists","CollectionType":"playlists"}"# : ""
            return (200, #"{"Items":[\#(films)\#(playlists)]}"#)
        }
        defer { stop() }
        await model.loadLibraries()
        model.showSection(.library("lp"))
        let first = await model.changeList(.playlist, deletes: true) { try await $0.deletePlaylist(playlistId: "p1") }
        XCTAssertNil(first)
        XCTAssertTrue(model.libraries.contains { $0.id == "lp" }, "there is still one")
        XCTAssertEqual(model.selectedSection, .library("lp"))
        let last = await model.changeList(.playlist, deletes: true) { try await $0.deletePlaylist(playlistId: "p2") }
        XCTAssertNil(last)
        XCTAssertEqual(model.libraries.map(\.id), ["lib-movies"])
        XCTAssertEqual(model.selectedSection, .home, "its page no longer exists")
    }

    @MainActor
    func testOfflineNothingIsChanged() async throws {
        let (model, requests, stop) = try await makeModel()
        defer { stop() }
        model.isServerUnreachable = true
        let failure = await model.changeList(.playlist) { try await $0.renamePlaylist(playlistId: "p1", name: "x") }
        XCTAssertNotNil(failure)
        XCTAssertTrue(requests.withLock { $0.isEmpty })
    }

    /// `[A, B, A, C]` started from its third row: B before, C after.
    @MainActor
    func testAListStartsFromThePlaceThatWasClicked() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop() }
        model.playList([film("a"), film("b"), film("a"), film("c")], startingAt: 2)
        XCTAssertEqual(model.videoQueue.map(\.id), ["b", "a", "c"])
        XCTAssertEqual(model.previousEpisode?.id, "b")
        XCTAssertEqual(model.upNext?.id, "c")
        model.playList([song("a"), film("x"), song("b"), song("a"), song("c")], startingAt: 3)
        XCTAssertEqual(model.musicQueue.map(\.id), ["b", "a", "c"])
        XCTAssertEqual(model.nextMusicTrack?.id, "c")
    }

    /// The content of a playlist arrives after the user has moved on to something else.
    @MainActor
    func testALatePlaylistStartsNothing() async throws {
        for switchesProfile in [true, false] {
            let latch = AsyncLatch()
            let (model, _, stop) = try await makeModel { line in
                guard line.contains("/Playlists/p1/Items") else { return nil }
                latch.requestReceived()
                return (200, #"{"Items":[{"Id":"old","Name":"Old","Type":"Movie","PlaylistItemId":"1"}]}"#)
            }
            defer { stop() }
            model.play(makeItem(id: "p1", type: "Playlist"))
            try await latch.waitForRequest()
            if switchesProfile { model.reset() } else { model.play(film("other")) }
            XCTAssertFalse(model.isResolvingPlayback, "another list can be started at once")
            latch.unblock()
            try await Task.sleep(nanoseconds: 250_000_000)
            XCTAssertEqual(model.playback?.movie.id, switchesProfile ? nil : "other")
            XCTAssertNil(model.offlineAlertMessage)
        }
    }

    // MARK: Changes made quickly

    private static let abc: @Sendable ([String]) -> String = { ids in
        #"{"Items":["# + ids.map { #"{"Id":"\#($0)","Name":"\#($0)","Type":"Movie","PlaylistItemId":"e\#($0)"}"# }.joined(separator: ",") + "]}"
    }

    /// An answer asked for before a change does not bring back the title just removed.
    @MainActor
    func testAnOldAnswerDoesNotUndoAChange() async throws {
        let latch = AsyncLatch()
        let state = OSAllocatedUnfairLock(initialState: (reads: 0, ids: ["a", "b", "c"]))
        let (model, _, stop) = try await makeModel { line in
            if line.hasPrefix("DELETE /Playlists/p1/Items") {
                state.withLock { $0.ids.removeAll { $0 == "b" } }
                return (204, "")
            }
            guard line.hasPrefix("GET /Playlists/p1/Items") else { return nil }
            // The second reading leaves with the list as it was, and arrives late.
            let (read, ids) = state.withLock { state in state.reads += 1; return (state.reads, state.ids) }
            if read == 2 { latch.requestReceived() }
            return (200, Self.abc(ids))
        }
        defer { stop() }
        let content = PlaylistContent(playlistId: "p1")
        await content.load(model)
        XCTAssertEqual(content.items.map(\.id), ["a", "b", "c"])
        let late = Task { await content.load(model) }
        try await latch.waitForRequest()
        content.remove(content.rows[1], model)
        latch.unblock()
        await late.value
        XCTAssertEqual(content.items.map(\.id), ["a", "c"])
        for _ in 0..<200 where content.pendingChanges > 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(content.items.map(\.id), ["a", "c"])
    }

    /// The old answer comes even later: the change is done, and the list already read again.
    @MainActor
    func testAnAnswerLateBySeveralReadingsIsIgnored() async throws {
        let latch = AsyncLatch()
        let state = OSAllocatedUnfairLock(initialState: (reads: 0, ids: ["a", "b", "c"]))
        let (model, _, stop) = try await makeModel { line in
            if line.hasPrefix("DELETE /Playlists/p1/Items") {
                state.withLock { $0.ids.removeAll { $0 == "b" } }
                return (204, "")
            }
            guard line.hasPrefix("GET /Playlists/p1/Items") else { return nil }
            let (read, ids) = state.withLock { state in state.reads += 1; return (state.reads, state.ids) }
            if read == 2 { latch.requestReceived() }
            return (200, Self.abc(ids))
        }
        defer { stop() }
        let content = PlaylistContent(playlistId: "p1")
        await content.load(model)
        let late = Task { await content.load(model) }
        try await latch.waitForRequest()
        content.remove(content.rows[1], model)
        for _ in 0..<150 where content.pendingChanges > 0 || state.withLock({ $0.reads }) < 3 { try await Task.sleep(nanoseconds: 10_000_000) }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(state.withLock { $0.reads }, 3, "read again before the old answer")
        latch.unblock()
        await late.value
        XCTAssertEqual(content.items.map(\.id), ["a", "c"])
    }

    /// The first change is refused: the next one was counted on a list that never existed.
    @MainActor
    func testAChangeMadeAfterARefusedOneIsNotSent() async throws {
        let (model, requests, stop) = try await makeModel { line in
            if line.hasPrefix("DELETE /Playlists/p1/Items") { return (403, "") }
            return line.hasPrefix("GET /Playlists/p1/Items") ? (200, Self.abc(["a", "b", "c"])) : nil
        }
        defer { stop() }
        let content = PlaylistContent(playlistId: "p1")
        await content.load(model)
        content.remove(content.rows[0], model)
        content.move(from: 1, to: 0, model)
        XCTAssertEqual(content.items.map(\.id), ["c", "b"], "shown at once")
        for _ in 0..<200 where content.pendingChanges > 0 || content.rows.count < 3 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(content.items.map(\.id), ["a", "b", "c"], "the real list")
        XCTAssertFalse(requests.withLock { $0.contains { $0.contains("/Move/") } })
        XCTAssertEqual(model.offlineAlertMessage, "You are not allowed to change this playlist.")
    }

    /// Opened from the search, a playlist is not in the library on screen: its old name came back.
    @MainActor
    func testANewNameShowsEverywhere() async throws {
        let refuses = OSAllocatedUnfairLock(initialState: false)
        let (model, _, stop) = try await makeModel { line in
            line.hasPrefix("POST /Playlists/p1 ") ? (refuses.withLock { $0 } ? 403 : 204, "") : nil
        }
        defer { stop() }
        var playlist = makeItem(id: "p1", type: "Playlist")
        playlist.name = "Halloween"
        model.remember([playlist])
        let failure = await model.renamePlaylist(playlist, to: "Spooky")
        XCTAssertNil(failure)
        XCTAssertEqual(model.movie(id: "p1")?.name, "Spooky")
        refuses.withLock { $0 = true }
        let refusal = await model.renamePlaylist(playlist, to: "Other")
        XCTAssertNotNil(refusal)
        XCTAssertEqual(model.movie(id: "p1")?.name, "Spooky")
    }

    /// A and B removed one after the other, A refused: only A comes back, in its place.
    func testARefusedRemovalOnlyPutsItsOwnFilmBack() {
        let before = ["a", "b", "c", "d"].map(film)
        func putBack(_ id: String, _ list: [String]) -> [String] { ListOrder.putBack(film(id), in: list.map(film), as: before).map(\.id) }
        XCTAssertEqual(putBack("a", ["c", "d"]), ["a", "c", "d"])
        XCTAssertEqual(putBack("c", ["a", "d"]), ["a", "c", "d"])
        XCTAssertEqual(putBack("d", ["a", "new"]), ["a", "d", "new"], "added meanwhile: it stays")
        XCTAssertEqual(putBack("b", ["a", "b"]), ["a", "b"], "already read again")
        XCTAssertEqual(putBack("b", []), ["b"])
    }

    @MainActor
    private func show(_ view: some View, _ model: AppModel) -> () -> Void {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.environment(model))
        window.orderFront(nil)
        return { window.close() }
    }

    @MainActor
    private func waitFor(_ requests: Requests, _ part: String, times: Int = 1) async -> Int {
        func count() -> Int { requests.withLock { $0.filter { $0.contains(part) }.count } }
        for _ in 0..<200 where count() < times { try? await Task.sleep(nanoseconds: 10_000_000) }
        return count()
    }

    /// Opened offline, then the server comes back: the covers and the right to change the list are asked for by themselves.
    @MainActor
    func testAPlaylistOpenedOfflineIsCompletedOnceBackOnline() async throws {
        let (model, requests, stop) = try await makeModel()
        defer { stop() }
        model.isServerUnreachable = true
        let close = show(PlaylistDetailView(playlist: makeItem(id: "p1", type: "Playlist")), model)
        defer { close() }
        _ = await waitFor(requests, "/Playlists/p1/Users/")
        let before = requests.withLock { $0.filter { $0.contains("/Playlists/p1/Users/") }.count }
        let coversBefore = requests.withLock { $0.filter { $0.contains("limit=24") }.count }
        XCTAssertEqual(coversBefore, 0)
        model.isServerUnreachable = false
        let rights = await waitFor(requests, "/Playlists/p1/Users/", times: before + 1)
        XCTAssertEqual(rights, before + 1)
        let covers = await waitFor(requests, "limit=24")
        XCTAssertEqual(covers, 1)
    }

    /// A film added from another page: the collection left open under it shows it on the way back.
    @MainActor
    func testAnOpenCollectionFollowsItsChanges() async throws {
        let (model, requests, stop) = try await makeModel { line in
            line.contains("parentId=box") ? (200, #"{"Items":[{"Id":"a","Name":"A","Type":"Movie"}],"TotalRecordCount":1}"#) : nil
        }
        defer { stop() }
        let close = show(FolderDetailView(folder: makeItem(id: "box", type: "BoxSet")), model)
        defer { close() }
        let first = await waitFor(requests, "parentId=box")
        XCTAssertEqual(first, 1)
        try await Task.sleep(nanoseconds: 150_000_000)
        _ = await model.changeList(.collection) { try await $0.addToCollection(collectionId: "box", itemIds: ["b"]) }
        let second = await waitFor(requests, "parentId=box", times: 2)
        XCTAssertEqual(second, 2)
    }

    /// A page was opened over the playlist while it was being deleted: that page stays.
    @MainActor
    func testADeletedPlaylistClosesItsOwnPageOnly() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop() }
        model.remember([makeItem(id: "p1", type: "Playlist"), film("a")])
        model.selectedSection = .favorites
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LibraryView().environment(model))
        window.orderFront(nil)
        defer { window.close() }
        func hosts(_ view: NSView?) -> [PageHostView] {
            guard let view else { return [] }
            return (view as? PageHostView).map { [$0] } ?? view.subviews.flatMap(hosts)
        }
        func wait(for count: Int) async -> [PageHostView] {
            for _ in 0..<300 where hosts(window.contentView).count != count { try? await Task.sleep(nanoseconds: 10_000_000) }
            try? await Task.sleep(nanoseconds: 400_000_000) // end of the fade
            return hosts(window.contentView)
        }
        _ = await wait(for: 1)
        model.openPage(.movie("p1"))
        _ = await wait(for: 2)
        model.openPage(.movie("a"))
        let opened = await wait(for: 3)
        XCTAssertEqual(opened.count, 3)
        let film = try XCTUnwrap(opened.first { !$0.isHidden })
        model.closePage(.movie("p1"))
        let left = await wait(for: 2)
        XCTAssertEqual(left.count, 2)
        XCTAssertTrue(left.contains { $0 === film && !$0.isHidden }, "the film is still on screen")
        // On top, it closes like with "Back".
        model.closePage(.movie("a"))
        let root = await wait(for: 1)
        XCTAssertEqual(root.count, 1)
    }

    @MainActor
    func testADoubleClickAddsOnce() async throws {
        let action = OneTimeAction()
        var count = 0
        var succeeds = false
        let work: @MainActor () async -> Bool = { count += 1; try? await Task.sleep(nanoseconds: 20_000_000); return succeeds }
        action.run(work)
        action.run(work)
        for _ in 0..<100 where action.isBusy { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(count, 1)
        succeeds = true
        action.run(work) // after a failure, it can be tried again
        try await Task.sleep(nanoseconds: 150_000_000)
        action.run(work) // done: the window is closing
        XCTAssertEqual(count, 2)
        XCTAssertTrue(action.isBusy)
    }

    @MainActor
    func testAnExpiredSessionIsSeenWhenTheListsAreRead() async throws {
        let (model, _, stop) = try await makeModel { _ in (401, "") }
        defer { stop() }
        let lists = await model.lists(.playlist)
        XCTAssertNil(lists)
        XCTAssertNil(model.client)
        XCTAssertEqual(model.loginError, AppModel.sessionExpiredMessage)
    }

    // MARK: Picture

    /// While the page of the old profile fades out, there is no profile at all.
    @MainActor
    func testAPhotoOfTheNextProfileIsNotForgotten() async throws {
        let (model, _, stop) = try await makeModel()
        defer { stop(); PlaylistPhotoStore.remove(for: "p7", owner: "srv-libuser-lib") }
        try PlaylistPhotoStore.save(Data([1]), for: "p7", owner: "srv-libuser-lib")
        let playlist = makeItem(id: "p7", type: "Playlist", ratio: 1)
        let client = model.client
        model.client = nil
        XCTAssertEqual(model.picture(of: playlist), .covers)
        model.client = client
        XCTAssertNotEqual(model.picture(of: playlist), .covers)
    }

    @MainActor
    func testAPhotoGoesToNoOtherProfile() async throws {
        let latch = AsyncLatch()
        let (model, _, stop) = try await makeModel { line in
            guard line.contains("/Users/Me") else { return nil }
            latch.requestReceived()
            return (200, #"{"Policy":{}}"#)
        }
        let (other, _, stopOther) = try await makeModel()
        defer { stop(); stopOther() }
        let photo = try image(40, 20)
        let sending = Task { await model.setPhoto(photo, of: "p8") }
        try await latch.waitForRequest()
        model.client = JellyfinClient.restore(
            info: SessionInfo(serverUrl: try XCTUnwrap(other.client).serverUrl(), serverId: "srv2", userId: "user2", accessToken: "t"),
            cacheDir: FileManager.default.temporaryDirectory.path
        )
        model.listRights = ListRights(collections: false, pictures: false)
        latch.unblock()
        _ = await sending.value
        XCTAssertNil(PlaylistPhotoStore.photo(of: "p8", owner: "srv2user2"))
        XCTAssertNil(PlaylistPhotoStore.photo(of: "p8", owner: "srv-libuser-lib"))
    }

    /// PNG of one colour.
    private func image(_ width: Int, _ height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(.init(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:]))
    }

    func testAPhotoIsReducedAndNeverSquare() throws {
        let landscape = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(PlaylistPhoto.prepare(try image(3000, 1500)))))
        XCTAssertEqual([landscape.pixelsWide, landscape.pixelsHigh], [1000, 500])
        // The server's own picture is square: a square photo must not be taken for it.
        let square = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(PlaylistPhoto.prepare(try image(1500, 1500)))))
        XCTAssertEqual([square.pixelsWide, square.pixelsHigh], [1000, 1001])
        XCTAssertTrue(PlaylistPicture.isPhoto(aspectRatio: 1000.0 / 1001.0))
        XCTAssertFalse(PlaylistPicture.isPhoto(aspectRatio: 1))
        XCTAssertFalse(PlaylistPicture.isPhoto(aspectRatio: nil))
        XCTAssertNil(PlaylistPhoto.prepare(Data("not an image".utf8)))
    }

    private static let titles: @Sendable ([String]) -> String = { ids in
        let items = ids.map { #"{"Id":"\#($0)","Name":"\#($0)","Type":"Movie","PlaylistItemId":"e\#($0)","ImageTags":{"Primary":"t\#($0)"}}"# }
        return #"{"Items":["# + items.joined(separator: ",") + "]}"
    }

    /// The server's picture stays the one of the first title: the app puts the covers together itself.
    @MainActor
    func testTheCoversFollowTheContent() async throws {
        let content = OSAllocatedUnfairLock(initialState: ["a"])
        let (model, _, stop) = try await makeModel { line in
            line.contains("/Playlists/p1/Items") && line.hasPrefix("GET") ? (200, Self.titles(content.withLock { $0 })) : nil
        }
        defer { stop() }
        var playlist = makeItem(id: "p1", type: "Playlist", ratio: 1)
        playlist.imageTags = [ImageTag(kind: "Primary", tag: "old")]
        XCTAssertEqual(model.picture(of: playlist), .covers)
        await model.loadCovers(of: "p1")
        XCTAssertEqual(model.playlistCovers["p1"]?.count, 1, "one title: its cover once, not four times")
        content.withLock { $0 = ["a", "b", "a", "c", "d", "e"] }
        let revision = model.listsRevision
        _ = await model.changeList(.playlist) { try await $0.addToPlaylist(playlistId: "p1", itemIds: ["b"]) }
        XCTAssertGreaterThan(model.listsRevision, revision, "the pictures on screen are read again")
        await model.loadCovers(of: "p1")
        XCTAssertEqual(model.playlistCovers["p1"]?.map { $0.pathComponents[2] }, ["a", "b", "c", "d"], "four different ones, in order")
    }

    @MainActor
    func testAnAdministratorSendsThePhotoToTheServer() async throws {
        let sent = OSAllocatedUnfairLock(initialState: false)
        let (model, requests, stop) = try await makeModel { line in
            if line.contains("/Users/Me") { return (200, #"{"Policy":{"IsAdministrator":true}}"#) }
            if line.hasPrefix("POST /Items/p1/Images/Primary") { sent.withLock { $0 = true }; return (204, "") }
            guard line.contains("ids=p1") else { return nil }
            let ratio = sent.withLock { $0 } ? "2" : "1"
            return (200, #"{"Items":[{"Id":"p1","Name":"P","Type":"Playlist","PrimaryImageAspectRatio":\#(ratio),"ImageTags":{"Primary":"new"}}]}"#)
        }
        defer { stop() }
        let playlist = makeItem(id: "p1", type: "Playlist", ratio: 1)
        let failure = await model.setPhoto(try image(200, 100), of: "p1")
        XCTAssertNil(failure)
        guard case .photo(let url) = model.picture(of: playlist) else { return XCTFail("the photo must show at once") }
        XCTAssertTrue(url.absoluteString.contains("tag=new"), url.absoluteString)
        XCTAssertNil(PlaylistPhotoStore.photo(of: "p1", owner: "srv-libuser-lib"), "nothing kept on this Mac")
        XCTAssertTrue(model.canRemovePhoto(of: playlist))
        model.listRights = ListRights(collections: true, pictures: false)
        XCTAssertFalse(model.canRemovePhoto(of: playlist), "the server would refuse")
        XCTAssertTrue(requests.withLock { $0.contains { $0.hasPrefix("POST /Items/p1/Images/Primary") } })
    }

    @MainActor
    func testAnotherAccountKeepsThePhotoOnThisMac() async throws {
        let (model, requests, stop) = try await makeModel { $0.contains("/Users/Me") ? (200, #"{"Policy":{}}"#) : nil }
        defer { stop() }
        let playlist = makeItem(id: "p9", type: "Playlist", ratio: 1)
        for size in [100, 120] { // the second one replaces the first
            let failure = await model.setPhoto(try image(200, size), of: "p9")
            XCTAssertNil(failure)
        }
        guard case .photo(let url) = model.picture(of: playlist) else { return XCTFail("photo expected") }
        XCTAssertTrue(url.isFileURL)
        let kept = try FileManager.default.contentsOfDirectory(atPath: PlaylistPhotoStore.folder.path).filter { $0.contains("_p9_") }
        XCTAssertEqual(kept, [url.lastPathComponent])
        XCTAssertFalse(requests.withLock { $0.contains { $0.contains("/Images/") } }, "the server is not asked for what it would refuse")
        XCTAssertEqual(model.picture(of: makeItem(id: "p", type: "Playlist", ratio: 1)), .covers, "not the photo of another playlist")

        XCTAssertTrue(model.canRemovePhoto(of: playlist))
        let removal = await model.removePhoto(of: "p9")
        XCTAssertNil(removal)
        XCTAssertEqual(model.picture(of: playlist), .covers)
        XCTAssertFalse(model.canRemovePhoto(of: playlist))
        let unreadable = await model.setPhoto(Data("text".utf8), of: "p9")
        XCTAssertEqual(unreadable, "This file is not a readable image.")
    }

    // MARK: Pure functions

    func testTheServerWantsThePlaceOnceMoved() {
        // Dropped before the third row (2), from the first one: it ends second.
        XCTAssertEqual(ListOrder.finalIndex(from: 0, droppedAt: 2), 1)
        XCTAssertEqual(ListOrder.finalIndex(from: 0, droppedAt: 4), 3)
        XCTAssertEqual(ListOrder.finalIndex(from: 3, droppedAt: 0), 0)
        for source in 0..<5 {
            for destination in 0...5 where destination != source && destination != source + 1 {
                var swiftUI = Array(0..<5)
                swiftUI.move(fromOffsets: IndexSet(integer: source), toOffset: destination)
                XCTAssertEqual(swiftUI.firstIndex(of: source), ListOrder.finalIndex(from: source, droppedAt: destination))
            }
        }
    }

    func testRowsOfAnItemPresentTwiceStayDistinct() {
        let entries = ["e1", "e2", "e1"].map { PlaylistEntry(item: film("x"), entryId: $0) }
        XCTAssertEqual(Set(PlaylistContent.Row.rows(entries).map(\.id)).count, 3)
    }

    func testTextsAndWhatAListTakes() {
        var episode = makeItem(type: "Episode")
        episode.seriesName = "The Explorers"
        episode.parentIndexNumber = 1
        episode.indexNumber = 2
        XCTAssertEqual(PlaylistText.details(of: episode), "The Explorers · S1:E2")
        XCTAssertEqual(PlaylistText.summary(of: [film("a")]), "1 item")
        XCTAssertTrue(makeItem(type: "Series").canJoinList)
        for type in ["Playlist", "BoxSet", "Book", "Folder", "Trailer"] { XCTAssertFalse(makeItem(type: type).canJoinList, type) }
        XCTAssertFalse(makeItem(type: "Playlist").isMusicAlbum, "a playlist of films no longer opens as an album")
        XCTAssertEqual(SearchGrouping.sections(from: [makeItem(type: "Playlist")]).map(\.title), ["Playlists"])
    }
}
