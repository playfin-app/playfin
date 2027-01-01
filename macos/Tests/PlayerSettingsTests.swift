import XCTest
import AppKit
@testable import Playfin

final class PlayerSettingsTests: XCTestCase {
    func testPlayerOptionsComeFromTheSavedSettings() {
        var settings = defaultSettings()
        settings.cachePreset = "low"
        settings.hardwareDecoding = false
        let options = Dictionary(uniqueKeysWithValues: PlayerOptions.current(settings: settings).map { ($0.name, $0.value) })
        XCTAssertEqual(options["hwdec"], "no")
        XCTAssertEqual(options["demuxer-max-bytes"], "50MiB")
        XCTAssertEqual(options["cache-secs"], "30")
    }

    func testSettingsAreSavedAndReloaded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(dir: dir.path)
        var settings = defaultSettings()
        settings.skipForwardSeconds = 30
        settings.autoPlayNext = false
        _ = try store.save(settings: settings)
        let reloaded = SettingsStore(dir: dir.path).load()
        XCTAssertEqual(reloaded.skipForwardSeconds, 30)
        XCTAssertFalse(reloaded.autoPlayNext)
    }

    @MainActor
    func testSettingsModelPersistsEveryChangeAndClampsInvalidValues() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = SettingsModel(directory: dir)
        model.values.skipBackSeconds = 999
        XCTAssertEqual(model.values.skipBackSeconds, 120, "the core brings the value back into the allowed range")
        model.values.subtitleSize = "large"
        XCTAssertEqual(SettingsModel(directory: dir).values.subtitleSize, "large")
    }

    func testCustomMpvOptionsAreValidatedByTheCore() {
        XCTAssertNoThrow(try validateCustomMpvOptions(text: "cache-secs=900"))
        XCTAssertThrowsError(try validateCustomMpvOptions(text: "script=/tmp/x.lua"))
    }

    func testSkipIconsFallBackWhenThereIsNoSymbolForTheDuration() {
        XCTAssertEqual(AppSettings.skipIcon(forward: true, seconds: 30), "goforward.30")
        XCTAssertEqual(AppSettings.skipIcon(forward: false, seconds: 7), "gobackward")
    }

    func testNextEpisodeIsTheOneAfterTheFinishedOne() {
        func ep(_ id: String) -> Movie {
            Movie(
                id: id, name: id, sortName: nil, productionYear: nil, premiereDate: nil, runTimeTicks: nil,
                container: nil, overview: nil, communityRating: nil, criticRating: nil, officialRating: nil,
                genres: [], dateCreated: nil, people: [], userData: nil, seriesName: nil, seriesId: nil, seasonId: nil,
                seasonName: nil, indexNumber: nil, parentIndexNumber: nil, itemType: "Episode", width: nil,
                height: nil, primaryBlurHash: nil, primaryImageAspectRatio: nil
            )
        }
        let list = [ep("e1"), ep("e2"), ep("e3")]
        XCTAssertEqual(PlaybackChooser.episode(after: "e1", in: list)?.id, "e2")
        XCTAssertNil(PlaybackChooser.episode(after: "e3", in: list), "last episode: nothing after")
        XCTAssertNil(PlaybackChooser.episode(after: "inconnu", in: list))
    }

    func testSystemLanguageCodes() {
        XCTAssertEqual(PlayerOptions.systemLanguageCodes(["fr-CA", "en-US", "fr-FR"]), ["fr", "en"])
    }

    func testResumeRule() {
        let hour: Int64 = 36_000_000_000
        XCTAssertEqual(ResumeRule.startSeconds(positionTicks: 0, runTimeTicks: hour, itemType: "Movie"), 0)
        XCTAssertEqual(ResumeRule.startSeconds(positionTicks: hour / 40, runTimeTicks: hour, itemType: "Movie"), 0, "under 5%: from the start")
        XCTAssertEqual(ResumeRule.startSeconds(positionTicks: hour / 2, runTimeTicks: hour, itemType: "Movie"), 1800)
        XCTAssertEqual(ResumeRule.startSeconds(positionTicks: hour * 95 / 100, runTimeTicks: hour, itemType: "Movie"), 0, "beyond 90%: finished")
        XCTAssertEqual(ResumeRule.startSeconds(positionTicks: 600_000_000, runTimeTicks: nil, itemType: "Movie"), 60, "unknown duration: position kept")
        // An audiobook resumes where it was stopped, however early or late.
        for position in [hour * 25 / 60, hour * 555 / 60] {
            XCTAssertEqual(
                ResumeRule.startSeconds(positionTicks: position, runTimeTicks: 10 * hour, itemType: "AudioBook"), Double(position) / ticksPerSecond
            )
        }
    }

    @MainActor
    func testControllerTalksToAnEngineNotToMpv() {
        @MainActor final class FakeEngine: PlayerEngine {
            var calls: [String] = []
            func togglePause() { calls.append("pause") }
            func seek(relative seconds: Double) { calls.append("seek \(seconds)") }
            func seek(absolute seconds: Double) { calls.append("goto \(seconds)") }
            func setVolume(_ volume: Double) { calls.append("volume \(volume)") }
            func toggleMute() { calls.append("mute") }
            func setSpeed(_ speed: Double) { calls.append("speed \(speed)") }
            func selectAudio(id: Int) { calls.append("audio \(id)") }
            func selectSubtitle(id: Int?) { calls.append("sub \(String(describing: id))") }
            func setAspectRatio(_ ratio: String) {}
            func setPanScan(_ value: Double) {}
            func jumpToChapter(_ index: Int) {}
            func setSubtitlePosition(_ percent: Double) { calls.append("subpos \(percent)") }
            func setProperty(_ name: String, to value: String) { calls.append("\(name)=\(value)") }
        func setRenderingSuspended(_ suspended: Bool) {}
            var hostWindow: NSWindow? { nil }
        }
        let engine = FakeEngine()
        let controller = PlayerController()
        controller.engine = engine
        controller.togglePlayPause()
        controller.seek(relative: -10)
        XCTAssertEqual(engine.calls, ["pause", "seek -10.0"])
    }
}

@MainActor
final class SubtitleStyleTests: XCTestCase {
    func testTheStyleIsAppliedLiveAndNoneRemovesTheBox() {
        var settings = defaultSettings()
        settings.subtitleSize = "large"
        settings.subtitleBackground = "black"
        let boxed = Dictionary(SubtitleStyle.liveOptions(settings: settings), uniquingKeysWith: { _, last in last })
        XCTAssertEqual(boxed["sub-font-size"], "72")
        XCTAssertEqual(boxed["sub-border-style"], "background-box")

        settings.subtitleBackground = "none"
        let plain = Dictionary(SubtitleStyle.liveOptions(settings: settings), uniquingKeysWith: { _, last in last })
        XCTAssertEqual(plain["sub-border-style"], "outline-and-shadow", "the old box goes away")
        XCTAssertNil(plain["slang"], "only the style, not the track choice")
    }

    func testTheDelayMovesByTenthsAndResetsForTheNextItem() {
        XCTAssertEqual(SubtitleStyle.clampedDelay(0.30000001), 0.3)
        XCTAssertEqual(SubtitleStyle.clampedDelay(42), 10)
        XCTAssertEqual(SubtitleStyle.delayLabel(-1.5), "-1.5 s")
        XCTAssertEqual(SubtitleStyle.delayLabel(0), "0 s")

        let controller = PlayerController()
        controller.adjustSubtitleDelay(of: 1, by: 0.1)
        controller.adjustSubtitleDelay(of: 1, by: 0.1)
        controller.setSubtitleDelay(of: 2, to: -3)
        XCTAssertEqual([1, 2, 3, nil].map { controller.subtitleDelays[$0] }, [0.2, -3, 0, 0])
        controller.resetForNewItem()
        XCTAssertTrue(controller.subtitleDelays.isEmpty)
    }

    /// In another stream of the same video, the tracks have other numbers, and some arrive later.
    func testTheDelaysFollowTheirTracksToAnotherStream() {
        func track(_ id: Int, _ language: String?, _ title: String = "", forced: Bool = false) -> TrackItem {
            TrackItem(id: id, type: "sub", title: title, language: language, isSelected: false, isForced: forced)
        }
        var delays = SubtitleDelays()
        delays.set(1, for: 1)
        delays.set(-2, for: 3)
        delays.set(4, for: 4)
        delays.leave([track(1, "fre"), track(2, "eng"), track(3, "eng", "Canada"), track(4, "fre", forced: true)])
        XCTAssertEqual(delays[1], 0, "another track may have this number now")
        XCTAssertFalse(delays.find(in: []))
        XCTAssertTrue(delays.find(in: [track(5, "en"), track(7, "fr")]))
        XCTAssertEqual([5, 7].map { delays[$0] }, [-2, 1], "the only ones yet")
        XCTAssertTrue(delays.find(in: [track(5, "en"), track(6, "en", "Canada - English - SUBRIP"), track(7, "fr"), track(8, "fr", forced: true)]))
        XCTAssertEqual([5, 6, 7, 8].map { delays[$0] }, [0, -2, 1, 4], "a better one has arrived")
        delays.set(0, for: 6)
        delays.leave([track(5, "en"), track(6, "en", "Canada - English - SUBRIP"), track(7, "fr"), track(8, "fr", forced: true)])
        XCTAssertTrue(delays.find(in: [track(1, "fr"), track(2, "en", "Canada")]))
        XCTAssertEqual([1, 2].map { delays[$0] }, [1, 0], "set back to zero by the user")
    }
}

/// Stop report of the player: it carries the position to resume from, a wrong one loses it.
@MainActor
final class StopReportTests: AppTestCase {
    private func playback(_ url: String, from start: Double) -> Playback {
        Playback(movie: makeItem(type: "Movie"), url: url, httpHeader: "", startSeconds: start, subtitles: [])
    }

    /// One minute of silence (WAV, 8 kHz mono).
    private func silentFile() throws -> URL {
        let size: UInt32 = 60 * 8000 * 2
        var data = Data("RIFF".utf8)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        add(36 + size); data.append(Data("WAVEfmt ".utf8))
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(8000)); add(UInt32(16000)); add(UInt16(2)); add(UInt16(16))
        data.append(Data("data".utf8)); add(size)
        data.append(Data(count: Int(size)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jn-silence-\(UUID().uuidString).wav")
        try data.write(to: url)
        return url
    }

    func testClosingBeforeTheFileIsLoadedReportsNothing() {
        let view = MPVNSView(frame: .zero)
        var stops: [Double] = []
        view.onStop = { stops.append($0) }
        view.play(playback("http://127.0.0.1:9/video", from: 3600))
        view.destroy()
        XCTAssertEqual(stops, [], "a stop at 0 would erase the saved position")
    }

    func testClosingAPlaybackReportsWhereItIs() async throws {
        let file = try silentFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let view = MPVNSView(frame: .zero)
        var starts: [Double] = [], stops: [Double] = []
        view.onStart = { starts.append($0) }
        view.onStop = { stops.append($0) }
        view.play(playback(file.path, from: 30))
        for _ in 0..<250 where starts.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(starts, [30])

        // Next item in the same player, closed before it is loaded: only the first one is reported.
        view.finishCurrentItem()
        view.play(playback("http://127.0.0.1:9/video", from: 0))
        view.destroy()
        XCTAssertEqual(stops.count, 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(stops.first), 30)
    }
}
