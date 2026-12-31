import os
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
