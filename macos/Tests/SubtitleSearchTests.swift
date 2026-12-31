import AppKit
import os
import SwiftUI
import XCTest
@testable import Playfin

/// Subtitles looked for on the web by the server.
@MainActor
final class SubtitleSearchTests: AppTestCase {
    private typealias Requests = OSAllocatedUnfairLock<[String]>

    private func makeModel(_ answer: @escaping @Sendable (String) -> (Int, String)?) async throws -> (AppModel, Requests, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-subs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let requests = Requests(initialState: [])
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            requests.withLock { $0.append(line) }
            return answer(line) ?? (200, #"{"Items":[],"TotalRecordCount":0}"#)
        })
        return (makeLibraryModel(server: server, tempDir: dir), requests, {
            server.stop()
            try? FileManager.default.removeItem(at: dir)
        })
    }

    private nonisolated static func item(_ titles: [String]) -> String {
        let streams = titles.enumerated().map { index, title in
            #"{"Type":"Subtitle","Index":\#(index),"IsExternal":true,"Codec":"subrip","Language":"fre","DisplayTitle":"\#(title)"}"#
        }
        return #"{"Id":"film","MediaSources":[{"Id":"hd","MediaStreams":[\#(streams.joined(separator: ","))]}]}"#
    }

    private func film() -> Playback {
        Playback(movie: makeItem(id: "film", type: "Movie"), url: "http://localhost/v", httpHeader: "", startSeconds: 0, subtitles: [], versionId: "hd")
    }

    private let found = OnlineSubtitle(
        id: "p_1", name: "x", provider: "Open Subtitles", format: "srt", rating: 8.25, downloads: 1200, isExactMatch: true,
        isMachineTranslated: false, isForced: false, isHearingImpaired: true
    )

    /// The server answers at once, but the file only shows with the video a little later, and moves the others.
    func testTheNewSubtitlesAreWaitedFor() async throws {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let (model, requests, stop) = try await makeModel { line in
            if line.hasPrefix("POST") { return (204, "") }
            guard line.hasPrefix("GET /Items/film?") else { return nil }
            let count = reads.withLock { $0 += 1; return $0 }
            return (200, Self.item(count < 4 ? ["French - External"] : ["French - New", "French - External"]))
        }
        defer { stop() }
        model.playback = film()
        let search = SubtitleSearch()
        search.pause = .milliseconds(20)
        let added = await search.add(found, to: SubtitleTarget(film()), model)
        XCTAssertEqual(added?.title, "French - New")
        XCTAssertTrue(added?.url.contains("/hd/Subtitles/0/") == true, added?.url ?? "")
        XCTAssertNil(search.addingId)
        XCTAssertTrue(requests.withLock { $0.contains { $0.hasPrefix("POST /Items/hd/RemoteSearch/Subtitles/p_1") } }, "for the file being played")
    }

    func testSubtitlesThatNeverComeAreReported() async throws {
        let (model, _, stop) = try await makeModel { line in
            line.hasPrefix("POST") ? (204, "") : line.hasPrefix("GET /Items/film?") ? (200, Self.item(["French"])) : nil
        }
        defer { stop() }
        model.playback = film()
        let search = SubtitleSearch()
        search.pause = .milliseconds(5)
        search.attempts = 3
        let added = await search.add(found, to: SubtitleTarget(film()), model)
        XCTAssertNil(added)
        XCTAssertTrue(search.addingFailed)
        XCTAssertNotNil(model.client)
    }

    /// The next episode starts while the server gives its list: the subtitles are not for it.
    func testALateListIsNotForTheNextVideo() async throws {
        let latch = AsyncLatch()
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let (model, _, stop) = try await makeModel { line in
            if line.hasPrefix("POST") { return (204, "") }
            guard line.hasPrefix("GET /Items/film?") else { return nil }
            guard reads.withLock({ $0 += 1; return $0 }) > 1 else { return (200, Self.item(["French"])) }
            latch.requestReceived()
            return (200, Self.item(["French", "New"]))
        }
        defer { stop() }
        model.playback = film()
        let search = SubtitleSearch()
        search.pause = .milliseconds(5)
        let adding = Task { await search.add(found, to: SubtitleTarget(film()), model) }
        try await latch.waitForRequest()
        model.playback = Playback(movie: makeItem(id: "next", type: "Episode"), url: "http://localhost/n", httpHeader: "", startSeconds: 0, subtitles: [])
        latch.unblock()
        let added = await adding.value
        XCTAssertNil(added)
        XCTAssertFalse(search.addingFailed)
    }

    func testResultsBelongToTheirLanguage() async throws {
        let (model, _, stop) = try await makeModel { $0.contains("RemoteSearch") ? (200, "[]") : nil }
        defer { stop() }
        let search = SubtitleSearch()
        await search.search(language: "fr", for: SubtitleTarget(film()), model)
        XCTAssertEqual(search.language, "fr", "the window opens with it the next time")
        XCTAssertTrue(search.hasResults(in: "fr"))
        XCTAssertFalse(search.hasResults(in: "en"))
    }

    /// The player is closed, or another profile opened, while the server downloads: nobody waits for them any more.
    func testLeavingTheVideoStopsTheWait() async throws {
        for switchesProfile in [true, false] {
            let (model, requests, stop) = try await makeModel { line in
                line.hasPrefix("POST") ? (204, "") : line.hasPrefix("GET /Items/film?") ? (200, Self.item(["French"])) : nil
            }
            defer { stop() }
            model.playback = film()
            let search = SubtitleSearch()
            search.pause = .milliseconds(60)
            let adding = Task { await search.add(found, to: SubtitleTarget(film()), model) }
            for _ in 0..<200 where !requests.withLock({ $0.contains { $0.hasPrefix("POST") } }) { try await Task.sleep(nanoseconds: 5_000_000) }
            if switchesProfile { model.reset() } else { model.playback = nil }
            let added = await adding.value
            XCTAssertNil(added)
            XCTAssertFalse(search.addingFailed)
            XCTAssertLessThan(requests.withLock { $0.filter { $0.hasPrefix("GET /Items/film?") }.count }, 5)
        }
    }

    func testALateAnswerOfAnotherLanguageIsIgnored() async throws {
        let latch = AsyncLatch()
        let (model, _, stop) = try await makeModel { line in
            if line.contains("/Subtitles/fre") { latch.requestReceived(); return (200, #"[{"Id":"french"}]"#) }
            return line.contains("/Subtitles/eng") ? (200, #"[{"Id":"english"}]"#) : nil
        }
        defer { stop() }
        let search = SubtitleSearch()
        let first = Task { await search.search(language: "fr", for: SubtitleTarget(film()), model) }
        try await latch.waitForRequest()
        await search.search(language: "en", for: SubtitleTarget(film()), model)
        latch.unblock()
        await first.value
        guard case .found(let list) = search.state else { return XCTFail("results expected") }
        XCTAssertEqual(list.map(\.id), ["english"])
    }

    /// From the page of a video, nothing plays: the subtitles are still for it.
    func testSubtitlesAreAddedFromThePageOfAVideo() async throws {
        let isThere = OSAllocatedUnfairLock(initialState: false)
        let (model, _, stop) = try await makeModel { line in
            if line.contains("/Users/Me") { return (200, #"{"Policy":{"EnableSubtitleManagement":true}}"#) }
            if line.hasPrefix("POST") { isThere.withLock { $0 = true }; return (204, "") }
            return line.hasPrefix("GET /Items/film?") ? (200, Self.item(isThere.withLock { $0 } ? ["French", "New"] : ["French"])) : nil
        }
        defer { stop() }
        XCTAssertEqual(model.subtitleSearchAccess(for: makeItem(id: "film", type: "Movie")), .unavailable, "not known yet")
        await model.loadListRights()
        XCTAssertEqual(model.subtitleSearchAccess(for: makeItem(id: "film", type: "Movie")), .allowed)
        XCTAssertEqual(model.subtitleSearchAccess(for: makeItem(id: "show", type: "Series")), .unavailable)
        XCTAssertEqual(model.subtitleSearchAccess(for: nil), .unavailable)
        XCTAssertNil(model.playback)
        let search = SubtitleSearch()
        search.pause = .milliseconds(5)
        let added = await search.add(found, to: SubtitleTarget(itemId: "film"), model)
        XCTAssertNotNil(added)
        XCTAssertFalse(search.addingFailed)
    }

    /// Nothing found: the app says what the server lacks, as far as this account may know it.
    func testWhatTheServerLacks() async throws {
        func help(_ feature: PluginFeature, _ plugins: [(String, PluginState)]) -> PluginHelp {
            PluginHelp(feature, among: plugins.map { ServerPlugin(name: $0.0, state: $0.1) })
        }
        XCTAssertEqual(help(.subtitles, [("Subtitle Extract", .active), ("Trakt", .active)]), .missing, "it only reads those of the files")
        XCTAssertEqual(help(.subtitles, [("Subsonic", .active)]), .missing, "nothing to do with subtitles")
        XCTAssertEqual(help(.subtitles, [("Open Subtitles", .active)]), .ready("Open Subtitles"))
        XCTAssertEqual(help(.subtitles, [("Open Subtitles", .off), ("SubBuzz", .active)]), .ready("SubBuzz"), "one is enough")
        XCTAssertEqual(help(.lyrics, [("LrcLib Lyrics", .needsRestart)]), .needsRestart("LrcLib Lyrics"))
        XCTAssertEqual(help(.lyrics, [("LrcLib Lyrics", .off)]), .turnedOff("LrcLib Lyrics"))
        XCTAssertTrue(PluginHelp.missing.text(for: .subtitles).contains("opensubtitles.com"))
        XCTAssertTrue(PluginHelp.missing.text(for: .lyrics).contains("LrcLib Lyrics"))
        XCTAssertTrue(PluginHelp.unknown.text(for: .lyrics).contains("ask the person"))

        for (status, body, expected) in [(200, "[]", PluginHelp.missing), (403, "", .unknown)] {
            let (model, _, stop) = try await makeModel { $0.hasPrefix("GET /Plugins") ? (status, body) : nil }
            defer { stop() }
            let answer = await model.pluginHelp(for: .lyrics)
            XCTAssertEqual(answer, expected)
            XCTAssertNotNil(model.client, "not to be told is not a session that ended")
        }
        // Nothing to advise when the server said nothing. An expired session is one.
        for status in [500, 401] {
            let (model, requests, stop) = try await makeModel { $0.hasPrefix("GET /Plugins") ? (status, "") : nil }
            defer { stop() }
            model.isServerUnreachable = true
            let offline = await model.pluginHelp(for: .lyrics)
            XCTAssertNil(offline)
            XCTAssertFalse(requests.withLock { $0.contains { $0.hasPrefix("GET /Plugins") } })
            model.isServerUnreachable = false
            let answer = await model.pluginHelp(for: .lyrics)
            XCTAssertNil(answer)
            XCTAssertEqual(model.client == nil, status == 401)
        }
        let (model, _, stop) = try await makeModel { $0.contains("/Users/Me") ? (200, #"{"Policy":{"EnableSubtitleManagement":false}}"#) : nil }
        defer { stop() }
        await model.loadListRights()
        XCTAssertEqual(model.subtitleSearchAccess(for: makeItem(id: "film", type: "Movie")), .refused, "said, not hidden")
    }

    func testAForbiddenOrExpiredSearch() async throws {
        for (status, signsOut) in [(403, false), (401, true)] {
            let (model, _, stop) = try await makeModel { $0.contains("/RemoteSearch/") ? (status, "") : nil }
            defer { stop() }
            let search = SubtitleSearch()
            await search.search(language: "fr", for: SubtitleTarget(film()), model)
            guard case .failed(let message) = search.state else { return XCTFail("failure expected") }
            XCTAssertEqual(message.contains("does not allow"), !signsOut)
            XCTAssertEqual(model.client == nil, signsOut)
        }
    }

    func testWhoCanSearchAndTexts() async throws {
        let (model, _, stop) = try await makeModel { $0.contains("/Users/Me") ? (200, #"{"Policy":{"EnableSubtitleManagement":true}}"#) : nil }
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"))
        XCTAssertEqual(model.playerSubtitleSearch, .unavailable, "not known yet")
        await model.loadListRights()
        XCTAssertEqual(model.playerSubtitleSearch, .allowed)
        model.isServerUnreachable = true
        XCTAssertEqual(model.playerSubtitleSearch, .unavailable)
        model.isServerUnreachable = false
        model.play(makeItem(id: "clip", type: "Video"))
        XCTAssertEqual(model.playerSubtitleSearch, .unavailable, "the server only knows films and episodes")

        XCTAssertEqual(OnlineSubtitleText.badges(found), ["Made for this file", "SDH"])
        XCTAssertTrue(OnlineSubtitleText.details(found).hasPrefix("Open Subtitles · SRT · "), OnlineSubtitleText.details(found))
        let same = ExternalSubtitle(url: "1", title: "French", language: "fre")
        XCTAssertNil(SubtitleSearch.added(in: [same], since: [same]))
        XCTAssertNotNil(SubtitleSearch.added(in: [same, same], since: [same]), "a second one with the same name")
        // The same name twice: only the file tells which one is new, wherever the server puts it.
        let old = ExternalSubtitle(url: "/0/", title: "French", language: "fre", path: "/films/a.fre.srt")
        let new = ExternalSubtitle(url: "/0/", title: "French", language: "fre", path: "/films/a.fre.0.srt")
        let moved = ExternalSubtitle(url: "/1/", title: "French", language: "fre", path: "/films/a.fre.srt")
        XCTAssertEqual(SubtitleSearch.added(in: [new, moved], since: [old])?.path, new.path)
    }
}
