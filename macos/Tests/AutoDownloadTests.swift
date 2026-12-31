import AppKit
import os
import SwiftUI
import XCTest
@testable import Playfin

/// Next episodes downloaded by themselves.
@MainActor
final class AutoDownloadTests: AppTestCase {
    private func episode(_ id: String, watched: Bool = false) -> Movie {
        var item = makeItem(id: id, type: "Episode")
        item.seriesId = "show"
        item.userData = UserData(playbackPositionTicks: 0, played: watched, playedPercentage: nil)
        return item
    }

    func testOnlyWhatIsMissingAmongTheNextOnes() {
        let episodes = [episode("1"), episode("2"), episode("3", watched: true), episode("4"), episode("5")]
        func missing(_ id: String, _ count: Int, _ listed: Set<String> = []) -> [String] {
            AutoDownload.missing(after: id, in: episodes, count: count, listed: listed).map(\.id)
        }
        XCTAssertEqual(missing("1", 3), ["2", "4"], "three ahead, not three more")
        XCTAssertEqual(missing("1", 3, ["2"]), ["4"])
        XCTAssertEqual(missing("4", 10), ["5"])
        XCTAssertEqual(missing("5", 3), [])
        XCTAssertEqual(missing("unknown", 3), [])
        let folder = FileManager.default.temporaryDirectory
        XCTAssertEqual(AutoDownload.hasRoom(at: folder.appendingPathComponent("not/there/yet")), AutoDownload.hasRoom(at: folder))
    }

    /// One card for a series on the Downloads screen, and its episodes told apart on its page.
    func testDownloadedEpisodesAreGroupedBySeries() {
        func one(_ id: String, _ series: String, _ season: Int32?, _ number: Int32?) -> Movie {
            var item = makeItem(id: id, type: "Episode")
            (item.seriesId, item.seriesName, item.parentIndexNumber, item.indexNumber) = (series.lowercased(), series, season, number)
            item.name = "Title \(id)"
            return item
        }
        let items = [one("c", "One Piece", 2, 1), one("a", "One Piece", 1, 2), one("x", "Alone", 1, 1), one("b", "One Piece", 1, 10),
                     one("s", "One Piece", nil, nil), makeItem(id: "film", type: "Movie")]
        let series = DownloadedSeries.all(in: items)
        XCTAssertEqual(series.map(\.name), ["Alone", "One Piece"], "the film is not a series")
        XCTAssertEqual(series[1].seasons.map(\.title), ["Season 1", "Season 2", "Specials"])
        XCTAssertEqual(series[1].seasons.map { $0.episodes.map(DownloadedSeries.title) }, [["2 · Title a", "10 · Title b"], ["1 · Title c"], ["Title s"]])
        XCTAssertEqual(DownloadedSeries.count(1), "1 episode")
    }

    /// An episode that came by itself or with its season was never on screen: its page still opens without the network.
    func testTheEpisodeOfADownloadOpensOffline() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-offline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let server = try await MockHttpServer.start(
            handler: { _ in (200, #"{"Items":[],"TotalRecordCount":0}"#) },
            file: { $0.contains("/Download") ? Data(repeating: 7, count: 2_000) : nil }
        )
        defer { server.stop(); try? FileManager.default.removeItem(at: dir) }
        let model = makeLibraryModel(server: server, tempDir: dir)
        model.settings.values.downloadFolder = dir.path
        defer { model.settings.values.downloadFolder = "" }
        model.openDownloads(for: try XCTUnwrap(model.client))
        let id = "offline-\(UUID().uuidString)"
        var item = episode(id)
        item.seriesName = "Show"
        model.downloads.download([item])
        await waitUntil { model.downloads.downloadedIds.contains(id) }
        XCTAssertEqual(model.downloads.downloadedItems().map(\.id), [id])
        XCTAssertEqual(model.downloads.completedSizes[id], 2_000)
        XCTAssertNil(model.movie(id: id), "never shown before")

        XCTAssertGreaterThan(model.downloads.usedBytes, 0)

        model.isServerUnreachable = true
        server.stop()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ItemLoaderView(id: id).environment(model))
        window.orderFront(nil)
        defer { window.close() }
        await waitUntil(3) { model.movie(id: id) != nil }
        XCTAssertEqual(model.movie(id: id)?.seriesName, "Show")
        // Closed for another profile: nothing of this one is left. Opened again: everything is there.
        model.downloads.close()
        XCTAssertEqual(model.downloads.usedBytes, 0)
        XCTAssertEqual(model.downloads.downloadedItems().count, 0)
        model.openDownloads(for: try XCTUnwrap(model.client))
        XCTAssertEqual(model.downloads.downloadedItems().map(\.id), [id])
        XCTAssertGreaterThan(model.downloads.usedBytes, 0)

        model.downloads.remove(id)
        await waitUntil { model.downloads.downloadedIds.isEmpty }
        XCTAssertEqual(model.downloads.downloadedItems().count, 0)
    }

    func testTimeWatchedAtAnySpeed() {
        for (speed, seconds) in [(1.0, 60.0), (0.5, 60), (1.5, 60), (2, 60)] {
            var watched = AutoDownload.Watched()
            // A little late, as timers are.
            for tick in 0...6 { watched.add("1", at: Double(tick) * 10.2 * speed, speed: speed) }
            XCTAssertEqual(watched.seconds, seconds * 1.02 * speed, accuracy: 0.01, "\(speed)")
            watched.add("1", at: 1000, speed: speed)
            XCTAssertEqual(watched.seconds, seconds * 1.02 * speed, accuracy: 0.01, "a jump")
        }
    }

    func testTheNextEpisodesAreAskedForAfterTwoMinutes() async throws {
        let isBroken = OSAllocatedUnfairLock(initialState: true)
        let (model, requests) = try await connectedModel { line in
            guard line.hasPrefix("GET /Shows/show/Episodes") else { return nil }
            let items = (1...4).map { #"{"Id":"\#($0)","Name":"\#($0)","Type":"Episode","SeriesId":"show"}"# }.joined(separator: ",")
            return isBroken.withLock { $0 } ? (500, "") : (200, #"{"Items":[\#(items)],"TotalRecordCount":4}"#)
        }
        func asked() -> Int { requests.withLock { $0.filter { $0.hasPrefix("GET /Shows/show/Episodes") }.count } }
        model.openDownloads(for: try XCTUnwrap(model.client))
        let playback = Playback(movie: episode("1"), url: "http://localhost/v", httpHeader: "", startSeconds: 600, subtitles: [])
        /// The reports of the player, every ten seconds.
        func watch(_ seconds: ClosedRange<Int>, expensive: Bool = false, room: Bool = true) {
            for position in stride(from: seconds.lowerBound, through: seconds.upperBound, by: 10) {
                model.downloadNextEpisodes(after: playback, seconds: Double(position), isExpensive: expensive, hasRoom: { _ in room })
            }
        }
        watch(600...800)
        XCTAssertNil(model.episodeFollowed, "off at first")
        model.settings.values.downloadNextEpisodes = 2
        defer { model.settings.values.downloadNextEpisodes = 0 }
        model.watched = AutoDownload.Watched()
        watch(600...700)
        watch(2000...2010) // a jump is not time watched
        watch(0...0)
        XCTAssertNil(model.episodeFollowed)
        watch(0...100, expensive: true)
        model.streamingQuality = .low
        watch(110...120)
        model.streamingQuality = .original
        model.isServerUnreachable = true
        watch(130...140)
        model.isServerUnreachable = false
        watch(150...160, room: false)
        XCTAssertNil(model.episodeFollowed, "looked at again once there is room")
        XCTAssertEqual(asked(), 0)

        // The server fails once: tried again at the next report.
        watch(170...170)
        await waitUntil { asked() == 1 && model.episodeFollowed == nil }
        isBroken.withLock { $0 = false }
        watch(180...180)
        await waitUntil { model.downloads.listedIds == ["2", "3"] }
        XCTAssertEqual(model.downloads.listedIds, ["2", "3"])
        watch(190...190)
        XCTAssertEqual(asked(), 2, "once for each episode")

        // Deleted by the user: it does not come back, even when the episode is watched again.
        model.downloads.remove("2")
        await waitUntil { model.downloads.listedIds == ["3"] }
        model.episodeFollowed = nil
        watch(200...200)
        await waitUntil { asked() == 3 }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(model.downloads.listedIds, ["3"])
        model.downloads.remove("3")
        await waitUntil { model.downloads.listedIds.isEmpty }
    }
}
