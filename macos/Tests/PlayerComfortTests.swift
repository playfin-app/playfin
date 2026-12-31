import AppKit
import XCTest
@testable import Playfin

/// Second subtitles, picture of the video, sleep timer, clearer voices.
@MainActor
final class PlayerComfortTests: AppTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("jn-comfort-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func waitUntil(_ seconds: Double = 8, _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func subtitle(_ language: String, _ text: String) throws -> ExternalSubtitle {
        let file = folder.appendingPathComponent("\(language).srt")
        try "1\n00:00:00,000 --> 00:00:20,000\n\(text)\n".write(to: file, atomically: true, encoding: .utf8)
        return ExternalSubtitle(url: file.path, title: language, language: language)
    }

    private func save(_ data: Data, _ name: String = "film.mp4") throws -> URL {
        let file = folder.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }

    // MARK: Second subtitles

    func testTwoSubtitlesAtTheSameTime() async throws {
        let file = try save(try await TestVideo.make(seconds: 8))
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        let controller = player.controller
        player.play(file, subtitles: [try subtitle("fr", "Bonjour"), try subtitle("en", "Hello"), try subtitle("de", "Hallo")])
        await waitUntil { controller.isVideoShown && controller.subtitleTracks.count == 3 }
        XCTAssertEqual(controller.subtitleTracks.count, 3)
        func id(_ language: String) throws -> Int { try XCTUnwrap(controller.subtitleTracks.first { $0.language == language }?.id) }

        controller.selectSubtitle(id: try id("fr"))
        XCTAssertEqual(controller.secondSubtitleChoices.map(\.title).sorted(), ["English", "German"], "not the one already shown")
        controller.selectSecondSubtitle(id: try id("en"))
        try await Task.sleep(nanoseconds: 700_000_000) // read again from mpv
        XCTAssertEqual(controller.selectedSubtitleId, try id("fr"))
        XCTAssertEqual(controller.selectedSecondSubtitleId, try id("en"))
        XCTAssertEqual(controller.subtitleTracks.filter(\.isSelected).map(\.language), ["fr"], "the second one is not the current one")
        XCTAssertEqual(controller.subtitleTracks.filter(\.isSecond).map(\.language), ["en"])
        XCTAssertEqual(controller.currentTracks.secondSubtitleLanguage, "en")

        // The second one becomes the first: it is not shown twice.
        controller.selectSubtitle(id: try id("en"))
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(controller.selectedSubtitleId, try id("en"))
        XCTAssertNil(controller.selectedSecondSubtitleId)

        // C turns both off, then both on.
        controller.selectSecondSubtitle(id: try id("de"))
        controller.toggleSubtitles()
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertNil(controller.selectedSubtitleId)
        XCTAssertNil(controller.selectedSecondSubtitleId)
        controller.toggleSubtitles()
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(controller.selectedSubtitleId, try id("en"))
        XCTAssertEqual(controller.selectedSecondSubtitleId, try id("de"))
    }

    /// Another quality, or the next episode: the same two languages.
    func testTheSecondSubtitlesComeBackInAnotherStream() async throws {
        let file = try save(try await TestVideo.make(seconds: 8, sound: true))
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        let controller = player.controller
        let wanted = TrackPreference(subtitleLanguage: "fr", secondSubtitleLanguage: "en")
        player.play(file, tracks: wanted)
        await waitUntil { controller.isVideoShown }
        player.view.addSubtitles([try subtitle("fr", "Bonjour"), try subtitle("en", "Hello")]) // they arrive later
        await waitUntil { controller.selectedSecondSubtitleId != nil }
        let shown = controller.subtitleTracks
        XCTAssertEqual(shown.first { $0.id == controller.selectedSecondSubtitleId }?.language, "en")
        XCTAssertNotEqual(controller.selectedSecondSubtitleId, controller.selectedSubtitleId)
    }

    func testSubtitlesFoundOnlineAreShownAtOnce() async throws {
        let file = try save(try await TestVideo.make(seconds: 8, sound: true))
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        player.play(file, subtitles: [try subtitle("de", "Hallo")])
        await waitUntil { player.controller.isVideoShown && player.controller.subtitleTracks.count == 1 }
        let found = try subtitle("fr", "Bonjour")
        player.view.show(found)
        await waitUntil { player.controller.selectedSubtitleId != nil }
        XCTAssertEqual(player.controller.subtitleTracks.first(where: \.isSelected)?.language, "fr")
        player.view.addSubtitles([found])
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(player.controller.subtitleTracks.count, 2, "not added twice")
    }

    func testSubtitlesMadeOfPicturesAreNotOfferedAsSecondOnes() {
        func track(_ id: Int, _ language: String, _ codec: String) -> TrackItem {
            TrackItem(id: id, type: "sub", title: "", language: language, isSelected: false, codec: codec)
        }
        let tracks = [track(1, "eng", "hdmv_pgs_subtitle"), track(2, "eng", "subrip"), track(3, "fre", "ass")]
        let preference = TrackPreference(secondSubtitleLanguage: "en")
        XCTAssertEqual(TrackMemory.secondSubtitleChoice(tracks, preference: preference, first: 3), 2)
        XCTAssertNil(TrackMemory.secondSubtitleChoice(tracks, preference: preference, first: 2), "never the same twice")
        XCTAssertNil(TrackMemory.secondSubtitleChoice(tracks, preference: TrackPreference(), first: 3))
        // A choice saved by an older version of the app has no second language.
        let old = Data(#"{"audioLanguage":"fr","subtitlesOff":false}"#.utf8)
        XCTAssertEqual((try? JSONDecoder().decode(TrackPreference.self, from: old))?.audioLanguage, "fr")
        XCTAssertEqual(SubtitleLayout.secondPosition(playerHeight: 760, controlsVisible: false), 0)
        XCTAssertEqual(SubtitleLayout.secondPosition(playerHeight: 760, controlsVisible: true), 25)
        XCTAssertEqual(SubtitleLayout.secondPosition(playerHeight: 100, controlsVisible: true), 45)
    }

    // MARK: Picture of the video

    func testAPictureOfTheVideo() async throws {
        let file = try save(try await TestVideo.make(seconds: 6, sound: true))
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        let early = await player.view.captureFrame(withSubtitles: true)
        XCTAssertNil(early, "nothing on screen yet")
        player.play(file, subtitles: [try subtitle("fr", "XXXXXXXXXXXXXXXXXXXXXXXX")], tracks: TrackPreference(subtitleLanguage: "fr"))
        await waitUntil { player.controller.isVideoShown && player.controller.selectedSubtitleId != nil }
        try await Task.sleep(nanoseconds: 500_000_000)
        let with = await player.view.captureFrame(withSubtitles: true)
        let without = await player.view.captureFrame(withSubtitles: false)
        let plain = try XCTUnwrap(without?.image())
        XCTAssertEqual([plain.width, plain.height], [320, 180], "the size of the video, not of the window")
        XCTAssertEqual(without?.isHDR, false)
        if let folder = ProcessInfo.processInfo.environment["RENDER_SCREENSHOTS"], let shown = with?.image() {
            _ = try CaptureFile.save(shown, name: "capture", in: URL(fileURLWithPath: folder))
        }
        XCTAssertNotEqual(with?.pixels, without?.pixels, "the text is only on one of them")

        let first = try CaptureFile.save(plain, name: "a", in: folder)
        let second = try CaptureFile.save(plain, name: "a", in: folder)
        XCTAssertEqual([first, second].map(\.lastPathComponent), ["a.png", "a (2).png"], "never written over")
        XCTAssertNotNil(NSImage(contentsOf: second))

        player.controller.capture(title: "Alone", withSubtitles: false)
        await waitUntil { player.controller.notice != nil }
        let saved = try XCTUnwrap(player.controller.notice?.file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
        XCTAssertTrue(saved.path.hasPrefix(AppPaths.testRoot.path), "the tests write nothing in the user's Pictures")
    }

    func testTheNameOfAPictureIsAlwaysAllowed() {
        XCTAssertEqual(CaptureFile.name(title: "Alone - S3:E1 - A/B", seconds: 754), "Alone - S3 E1 - A B - 12.34")
        XCTAssertEqual(CaptureFile.name(title: "../../etc", seconds: 3661), "etc - 1.01.01")
        XCTAssertEqual(CaptureFile.name(title: "//", seconds: 0), "Playfin - 00.00")
        XCTAssertLessThan(CaptureFile.name(title: String(repeating: "a", count: 400), seconds: 0).count, 140)
    }

    /// PQ pixels: a middle grey must stay a middle grey, not the pale one of the raw values.
    func testAnHDRPictureIsConverted() throws {
        // 0.5 in PQ is about 92 nits, nearly the white of an ordinary picture.
        let value = UInt16(0.38 * 65535) // about 26 nits
        var pixels = Data()
        for _ in 0..<(16 * 16) { for channel in [value, value, value, UInt16.max] { withUnsafeBytes(of: channel.littleEndian) { pixels.append(contentsOf: $0) } } }
        let frame = CapturedFrame(width: 16, height: 16, bytesPerRow: 16 * 8, pixels: pixels, isHDR: true)
        let image = try XCTUnwrap(frame.image())
        XCTAssertEqual(image.bitsPerComponent, 8)
        let color = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 8, y: 8))
        XCTAssertEqual(color.redComponent, color.blueComponent, accuracy: 0.02)
        XCTAssertGreaterThan(color.redComponent, 0.3)
        XCTAssertLessThan(color.redComponent, 0.8)
    }

    // MARK: Sound

    /// The filter follows the channels of the file, and the sound does not stop.
    func testClearerVoicesAreAppliedDuringThePlayback() async throws {
        let file = try save(try await TestVideo.make(seconds: 8, sound: true))
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        player.play(file)
        await waitUntil { player.controller.isVideoShown && player.controller.audioChannelCount > 0 }
        var settings = defaultSettings()
        settings.dialogueBoost = "strong"
        settings.nightMode = true
        player.view.setSound(settings)
        await waitUntil(3) { player.view.mpvProperty("af").contains("equalizer") }
        XCTAssertTrue(player.view.mpvProperty("af").contains("equalizer"), player.view.mpvProperty("af"))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNotEqual(player.view.mpvProperty("aid"), "no", "the sound is still there")
        XCTAssertEqual(player.view.mpvProperty("ad-lavc-ac3drc").prefix(1), "1")
        settings.dialogueBoost = "off"
        settings.nightMode = false
        player.view.setSound(settings)
        await waitUntil(3) { player.view.mpvProperty("af").isEmpty }
        XCTAssertEqual(player.view.mpvProperty("af"), "")

        // The next file does not start with a filter made for other channels.
        settings.dialogueBoost = "light"
        player.view.setSound(settings)
        await waitUntil(3) { !player.view.mpvProperty("af").isEmpty }
        player.play(try save(try await TestVideo.make(seconds: 4), "silent.mp4"))
        await waitUntil { player.view.mpvProperty("af").isEmpty }
        XCTAssertEqual(player.view.mpvProperty("af"), "")
    }

    // MARK: Sleep timer

    func testTheTimerFadesThenPauses() async throws {
        let file = try save(try await TestVideo.make(seconds: 20, sound: true))
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        let controller = player.controller
        player.play(file)
        await waitUntil { controller.isVideoShown }
        controller.volume = 80

        // Someone presses a key during the fade: the sound comes back, nothing stops.
        controller.fadeOutAndPause(over: 1)
        try await Task.sleep(nanoseconds: 500_000_000)
        controller.cancelFade()
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertFalse(controller.isPaused)
        XCTAssertEqual(Double(player.view.mpvProperty("volume")) ?? 0, 80, accuracy: 0.5)

        controller.fadeOutAndPause(over: 0.8)
        await waitUntil { controller.isPaused }
        XCTAssertTrue(controller.isPaused)
        await waitUntil { controller.notice != nil }
        XCTAssertEqual(controller.volume, 80, "the setting of the user")
        XCTAssertEqual(Double(player.view.mpvProperty("volume")) ?? 0, 80, accuracy: 0.5, "ready for the next time")
    }

    func testTheEndsOfTheTimer() async throws {
        let timer = SleepTimer()
        var ends = 0
        timer.onEnd = { ends += 1 }
        XCTAssertFalse(timer.itemFinished(), "off")

        timer.start(.minutes(30))
        XCTAssertEqual(timer.remaining(at: Date().addingTimeInterval(60 * 17.5)), "13 min")
        XCTAssertFalse(timer.itemFinished(), "the next episode still starts")
        XCTAssertEqual(timer.choice, .minutes(30))
        timer.run(for: .milliseconds(30), endsAt: Date())
        await waitUntil(2) { ends == 1 }
        XCTAssertEqual(ends, 1)
        XCTAssertEqual(timer.choice, .off, "once")

        timer.start(.minutes(15))
        timer.start(.endOfItem)
        XCTAssertNil(timer.endsAt)
        XCTAssertTrue(timer.itemFinished())
        XCTAssertFalse(timer.itemFinished(), "only this one")

        timer.start(.endOfChapter)
        timer.positionChanged(to: 100, chapter: 1)
        timer.positionChanged(to: 900, chapter: 4) // the user goes to another chapter
        timer.positionChanged(to: 901, chapter: 4)
        XCTAssertEqual(ends, 1)
        timer.positionChanged(to: 902, chapter: 5)
        XCTAssertEqual(ends, 2)
        XCTAssertEqual(timer.choice, .off)
    }

    // MARK: Are you still watching?

    func testAfterSeveralEpisodesTheAppAsks() async throws {
        let dir = folder
        let server = try await MockHttpServer.start(handler: { _ in (200, #"{"Items":[],"TotalRecordCount":0}"#) })
        defer { server.stop() }
        let model = makeLibraryModel(server: server, tempDir: dir)
        let saved = model.settings.values
        defer { model.settings.values = saved } // saved in a file that every test shares
        model.settings.values.autoPlayNext = true
        model.settings.values.askStillWatchingAfter = 2
        let films = (0..<8).map { makeItem(id: "f\($0)", type: "Movie") }
        model.playList(films)
        model.playbackFinished()
        model.playbackFinished()
        XCTAssertEqual(model.playback?.movie.id, "f2")
        model.playbackFinished()
        XCTAssertTrue(model.isAskingStillWatching)
        XCTAssertEqual(model.playback?.movie.id, "f2", "it waits for the answer")
        model.continueWatching()
        XCTAssertFalse(model.isAskingStillWatching)
        XCTAssertEqual(model.playback?.movie.id, "f3")

        // Someone touches the player from time to time: never asked.
        for _ in 0..<3 {
            model.userIsWatching()
            model.playbackFinished()
        }
        XCTAssertFalse(model.isAskingStillWatching)
        XCTAssertEqual(model.playback?.movie.id, "f6")
        model.sleepTimer.start(.endOfItem)
        model.playbackFinished()
        XCTAssertEqual(model.playback?.movie.id, "f6", "the sleep timer stops here")
        model.playback = nil
        model.sleepTimer.start(.minutes(15))
        model.stopMusic()
        XCTAssertEqual(model.sleepTimer.choice, .off, "nothing left to stop")

        XCTAssertFalse(StillWatching.mustAsk(startedAlone: 50, limit: 0))
        XCTAssertFalse(StillWatching.hasMoved(from: nil, to: .zero))
        XCTAssertFalse(StillWatching.hasMoved(from: .zero, to: CGPoint(x: 1, y: 1)))
        XCTAssertTrue(StillWatching.hasMoved(from: .zero, to: CGPoint(x: 9, y: 1)))
    }
}
