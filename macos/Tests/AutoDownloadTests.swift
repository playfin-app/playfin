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

    func testTheNextEpisodesAreAskedForAfterTwoMinutes() async throws {
        let isBroken = OSAllocatedUnfairLock(initialState: true)
        let (model, requests) = try await connectedModel { line in
            guard line.hasPrefix("GET /Shows/show/Episodes") else { return nil }
            let items = (1...4).map { #"{"Id":"\#($0)","Name":"\#($0)","Type":"Episode","SeriesId":"show"}"# }.joined(separator: ",")
            return isBroken.withLock { $0 } ? (500, "") : (200, #"{"Items":[\#(items)],"TotalRecordCount":4}"#)
        }
        func asked() -> Int { requests.withLock { $0.filter { $0.hasPrefix("GET /Shows/show/Episodes") }.count } }
        let playback = Playback(movie: episode("1"), url: "http://localhost/v", httpHeader: "", startSeconds: 600, subtitles: [])
        func watch(until seconds: Double, expensive: Bool = false) {
            model.downloadNextEpisodes(after: playback, seconds: seconds, isExpensive: expensive)
        }
        watch(until: 900)
        XCTAssertNil(model.episodeFollowed, "off at first")
        model.settings.values.downloadNextEpisodes = 2
        defer { model.settings.values.downloadNextEpisodes = 0 }
        watch(until: 700)
        watch(until: 900, expensive: true)
        model.streamingQuality = .low
        watch(until: 900)
        model.streamingQuality = .original
        model.isServerUnreachable = true
        watch(until: 900)
        model.isServerUnreachable = false
        XCTAssertNil(model.episodeFollowed)
        XCTAssertEqual(asked(), 0)

        // The server fails once: tried again at the next report.
        watch(until: 720)
        await waitUntil { asked() == 1 && model.episodeFollowed == nil }
        isBroken.withLock { $0 = false }
        watch(until: 730)
        await waitUntil { !model.autoDownloaded.isEmpty }
        XCTAssertEqual(model.autoDownloaded, ["2", "3"])
        watch(until: 740)
        XCTAssertEqual(asked(), 2, "once for each episode")
    }
}
