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
    func testOfflineNothingIsChanged() async throws {
        let (model, requests, stop) = try await makeModel()
        defer { stop() }
        model.isServerUnreachable = true
        let failure = await model.changeList(.playlist) { try await $0.renamePlaylist(playlistId: "p1", name: "x") }
        XCTAssertNotNil(failure)
        XCTAssertTrue(requests.withLock { $0.isEmpty })
    }

    // MARK: Picture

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

        let removal = await model.removePhoto(of: "p9")
        XCTAssertNil(removal)
        XCTAssertEqual(model.picture(of: playlist), .covers)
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
        XCTAssertEqual(Set(PlaylistDetailView.Row.rows(entries).map(\.id)).count, 3)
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
