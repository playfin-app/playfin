import XCTest
@testable import Playfin

/// A video of the real server, in the real player.
@MainActor
final class LivePlaybackTests: LiveTestCase {
    /// Two subtitles with their own delays, while the server converts the video to another quality and back.
    func testTheDelaysOfTwoSubtitlesThroughAChangeOfQuality() async throws {
        let model = try await model(.admin)
        let film = try await item("Grand Voyage", XCTUnwrap(model.client))
        let live = LivePlayer(model, film)
        defer { live.close() }
        let controller = live.controller
        model.play(film, fromStart: true, tracks: TrackPreference(audioLanguage: "en"))
        // Three inside the file, one beside it.
        await waitUntil(20) { controller.isVideoShown && controller.subtitleTracks.count == 4 }
        XCTAssertEqual(controller.subtitleTracks.count, 4, "\(controller.subtitleTracks)")
        XCTAssertEqual(controller.audioTracks.count, 3)
        XCTAssertNil(model.playback?.conversion, "played as it is")

        func track(_ language: String, external: Bool = false, hearingImpaired: Bool = false) throws -> TrackItem {
            try XCTUnwrap(controller.subtitleTracks.first {
                TrackGrouping.languageCode($0.language) == language && (TrackGrouping.kind(of: $0) == .sdh) == hearingImpaired && (!external || $0.title.contains("Québec"))
            }, "\(language): \(controller.subtitleTracks.map { ($0.title, $0.language ?? "-") })")
        }
        controller.selectSubtitle(id: try track("fr", external: true).id)
        controller.selectSecondSubtitle(id: try track("en").id)
        controller.setSubtitleDelay(of: try track("fr", external: true).id, to: -1.5)
        controller.setSubtitleDelay(of: try track("en").id, to: 0.7)
        func expectDelays(_ message: String, line: UInt = #line) async {
            await waitUntil(8) { live.number("sub-delay") == -1.5 && live.number("secondary-sub-delay") == 0.7 }
            XCTAssertEqual(live.number("sub-delay"), -1.5, message, line: line)
            XCTAssertEqual(live.number("secondary-sub-delay"), 0.7, message, line: line)
            let (first, second) = (controller.subtitleTracks.first(where: \.isSelected), controller.subtitleTracks.first(where: \.isSecond))
            XCTAssertEqual(first?.title.contains("Québec"), true, "\(message): \(first?.title ?? "none")", line: line)
            XCTAssertEqual(TrackGrouping.languageCode(second?.language), "en", message, line: line)
        }
        await expectDelays("as it is")
        controller.seek(absolute: 120)
        await waitUntil { abs((live.number("time-pos") ?? 0) - 120) < 3 }

        for (quality, isConverted) in [(StreamingQuality.low, true), (.original, false)] {
            let current = try XCTUnwrap(model.playback)
            model.changeQuality(quality, of: current, at: controller.resumePosition(of: current), tracks: controller.currentTracks)
            await waitUntil(40) {
                live.player.view.currentURL != current.url && live.player.view.mpvProperty("path") == live.player.view.currentURL
                    && controller.isVideoShown && controller.subtitleTracks.count == 4
            }
            XCTAssertEqual(controller.subtitleTracks.count, 4, "\(controller.subtitleTracks.map(\.title))")
            XCTAssertEqual(live.number("width"), isConverted ? 854 : 1920, "the picture of this quality")
            XCTAssertNil(model.offlineAlertMessage)
            XCTAssertEqual(model.playback?.conversion != nil, isConverted, quality.rawValue)
            await expectDelays(quality.rawValue)
            await waitUntil(8) { abs((live.number("time-pos") ?? 0) - 123) < 12 }
            XCTAssertEqual(live.number("time-pos") ?? 0, 123, accuracy: 12, "at the same place")
        }
    }
}
