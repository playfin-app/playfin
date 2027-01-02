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
        let file = try save(try await TestVideo.make(seconds: 12))
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        let controller = player.controller
        player.play(file, subtitles: [try subtitle("fr", "Bonjour"), try subtitle("en", "Hello"), try subtitle("de", "Hallo")])
        await waitUntil { controller.isVideoShown && controller.subtitleTracks.count == 3 }
        XCTAssertEqual(controller.subtitleTracks.count, 3)
        func id(_ language: String) throws -> Int { try XCTUnwrap(controller.subtitleTracks.first { $0.language == language }?.id) }
        /// What mpv shows, then what the app says once it has read it again.
        func expect(
            _ first: Int?, _ second: Int?, _ message: String, line: UInt = #line, _ change: () -> Void
        ) async {
            func text(_ id: Int?) -> String { id.map(String.init) ?? "no" }
            let reads = player.view.trackReads
            change()
            await waitUntil(4) { player.view.mpvProperty("sid") == text(first) && player.view.mpvProperty("secondary-sid") == text(second) }
            XCTAssertEqual(player.view.mpvProperty("sid"), text(first), message, line: line)
            XCTAssertEqual(player.view.mpvProperty("secondary-sid"), text(second), message, line: line)
            await waitUntil(4) {
                player.view.trackReads > reads && controller.subtitleTracks.first(where: \.isSelected)?.id == first
                    && controller.subtitleTracks.first(where: \.isSecond)?.id == second
            }
            XCTAssertGreaterThan(player.view.trackReads, reads, message, line: line)
            XCTAssertEqual(controller.subtitleTracks.first(where: \.isSelected)?.id, first, message, line: line)
            XCTAssertEqual(controller.subtitleTracks.first(where: \.isSecond)?.id, second, message, line: line)
            XCTAssertEqual(controller.selectedSubtitleId, first, message, line: line)
            XCTAssertEqual(controller.selectedSecondSubtitleId, second, message, line: line)
        }

        controller.selectSubtitle(id: try id("fr"))
        XCTAssertEqual(controller.secondSubtitleGroups.map(\.name).sorted(), ["English", "German"], "not the one already shown")
        let (french, english, german) = (try id("fr"), try id("en"), try id("de"))
        await expect(french, english, "both") { controller.selectSecondSubtitle(id: english) }
        XCTAssertEqual(controller.currentTracks.secondSubtitleLanguage, "en")
        await expect(english, nil, "the second one becomes the first: not shown twice") { controller.selectSubtitle(id: english) }
        await expect(english, german, "another second one") { controller.selectSecondSubtitle(id: german) }
        await expect(nil, nil, "C turns both off") { controller.toggleSubtitles() }
        await expect(english, german, "and both on") { controller.toggleSubtitles() }
    }

    /// What a real server answers: the title of a track is not the same in the file and after a conversion.
    func testASubtitleIsFoundAgainByItsTitle() {
        func track(_ id: Int, _ language: String, _ title: String = "") -> TrackItem {
            TrackItem(id: id, type: "sub", title: title, language: language, isSelected: false)
        }
        let quebec = "Québec - French (Canada) - SUBRIP - External"
        let inFile = [track(1, "fre"), track(2, "eng"), track(3, "eng", "English SDH"), track(4, "fr-ca", quebec)]
        let converted = [track(1, "fr-ca", quebec), track(2, "eng", "English SDH - Hearing Impaired - SUBRIP"), track(3, "eng", "English - SUBRIP"), track(4, "fra", "French - SUBRIP")]
        for (here, there) in [(1, 4), (4, 1), (2, 3), (3, 2)] {
            for (from, to, id, expected) in [(inFile, converted, here, there), (converted, inFile, there, here)] {
                let chosen = TrackMemory.preference(audio: nil, subtitle: from.first { $0.id == id }, second: from.first { $0.id == id })
                XCTAssertEqual(TrackMemory.subtitleChoice(to, preference: chosen), .some(expected), "\(from[id - 1])")
                XCTAssertEqual(TrackMemory.secondSubtitleChoice(to, preference: chosen, first: nil), expected, "\(from[id - 1])")
            }
        }
        // Saved by a former version, without titles.
        let old = TrackPreference(subtitleLanguage: "fr", subtitleKind: TrackKind.main.rawValue)
        XCTAssertEqual(TrackMemory.subtitleChoice(inFile, preference: old), .some(1))
    }

    /// The format and "external" are not said twice, whatever the language of the server.
    func testTheNameGivenByTheServerIsNotRepeated() {
        func detail(_ title: String, external: Bool = true, language: String = "en") -> String {
            TrackGrouping.detail(
                TrackItem(id: 1, type: "sub", title: title, language: language, isSelected: false, codec: "subrip", isExternal: external), languageName: "English"
            )
        }
        XCTAssertEqual(detail("Québec - French (Canada) - SUBRIP - Externe", language: "fr"), "Québec · French (Canada) · SUBRIP · external")
        XCTAssertEqual(detail("English - SUBRIP"), "SUBRIP · external")
        XCTAssertEqual(detail("English SDH - Hearing Impaired - SUBRIP"), "English SDH · Hearing Impaired · SUBRIP · external")
        XCTAssertEqual(detail("My - own title", external: false), "My - own title · SUBRIP", "the title of a file stays as it is")
    }

    /// The files arrive one by one: the first one of the right language is only kept until the right one comes.
    func testABetterSubtitleReplacesTheFirstOne() {
        let controller = PlayerController()
        let audio = [TrackItem(id: 1, type: "audio", title: "", language: "fr", isSelected: true)]
        func arrive(_ tracks: [(Int, String, String)]) {
            let (first, second) = (controller.selectedSubtitleId, controller.selectedSecondSubtitleId)
            controller.update(
                position: 1, duration: 100, isPaused: false, volume: 100, isMuted: false, speed: 1, audioTracks: audio,
                subtitleTracks: tracks.map { TrackItem(id: $0.0, type: "sub", title: $0.2, language: $0.1, isSelected: $0.0 == first, isSecond: $0.0 == second) },
                selectedAudioId: 1, selectedSubtitleId: first, selectedSecondSubtitleId: second
            )
        }
        func open() {
            controller.prepare(for: Playback(
                movie: makeItem(id: "film", type: "Movie"), url: "http://localhost/v", httpHeader: "", startSeconds: 0, subtitles: [],
                initialTracks: TrackPreference(
                    subtitleLanguage: "fr", subtitleKind: 0, secondSubtitleLanguage: "en", secondSubtitleKind: 0,
                    subtitleTitle: "Québec - French - External", secondSubtitleTitle: ""
                )
            ))
        }
        let (plain, sdh, english, quebec) = ((1, "fr", ""), (2, "en", "SDH"), (3, "en", ""), (4, "fr", "Québec - French - External"))
        open()
        arrive([plain, sdh])
        XCTAssertEqual([controller.selectedSubtitleId, controller.selectedSecondSubtitleId], [1, 2], "the best ones yet")
        arrive([plain, sdh, english])
        XCTAssertEqual([controller.selectedSubtitleId, controller.selectedSecondSubtitleId], [1, 3])
        arrive([plain, sdh, english, quebec])
        XCTAssertEqual([controller.selectedSubtitleId, controller.selectedSecondSubtitleId], [4, 3])

        open()
        arrive([plain, sdh])
        controller.selectSubtitle(id: 2)
        arrive([plain, sdh, english, quebec])
        XCTAssertEqual(controller.selectedSubtitleId, 2, "chosen by the user meanwhile")
    }

    /// One of the two can be in sync, and not the other: each track keeps its own delay, wherever it is shown.
    func testEachSubtitleHasItsOwnDelay() async throws {
        let file = try save(try await TestVideo.make(seconds: 12, sound: true))
        let subtitles = [try subtitle("fr", "Bonjour"), try subtitle("en", "Hello")]
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        let controller = player.controller
        func expect(_ bottom: Double, _ top: Double, _ message: String, line: UInt = #line) async {
            func read(_ name: String) -> Double? { Double(player.view.mpvProperty(name)) }
            await waitUntil(4) { read("sub-delay") == bottom && read("secondary-sub-delay") == top }
            XCTAssertEqual(read("sub-delay"), bottom, message, line: line)
            XCTAssertEqual(read("secondary-sub-delay"), top, message, line: line)
        }
        func id(_ language: String) throws -> Int { try XCTUnwrap(controller.subtitleTracks.first { $0.language == language }?.id) }
        player.play(file, subtitles: subtitles)
        await waitUntil { controller.isVideoShown && controller.subtitleTracks.count == 2 }
        let (french, english) = (try id("fr"), try id("en"))
        controller.selectSubtitle(id: french)
        controller.selectSecondSubtitle(id: english)
        controller.setSubtitleDelay(of: english, to: 1.5)
        await expect(0, 1.5, "only the second ones")
        controller.adjustSubtitleDelay(of: french, by: -0.3)
        await expect(-0.3, 1.5, "both")
        controller.selectSubtitle(id: english)
        await expect(1.5, 0, "the second ones are now at the bottom")
        controller.toggleSubtitles()
        await expect(0, 0, "off")
        controller.toggleSubtitles()
        await expect(1.5, 0, "and on")

        // Another quality: the same video, whose tracks may have other numbers.
        let tracks = controller.currentTracks
        player.play(file, subtitles: [try subtitle("de", "Hallo")] + subtitles, tracks: tracks)
        await waitUntil { controller.subtitleTracks.count == 3 && controller.subtitleTracks.first(where: \.isSelected)?.language == "en" }
        XCTAssertEqual(controller.subtitleTracks.first(where: \.isSelected)?.language, "en")
        await expect(1.5, 0, "the delay has followed")
        XCTAssertEqual(controller.subtitleDelays[try id("fr")], -0.3)
        XCTAssertEqual(controller.subtitleDelays[try id("de")], 0)

        controller.resetForNewItem()
        player.play(try save(try await TestVideo.make(seconds: 12), "next.mp4"), subtitles: subtitles)
        await waitUntil { controller.isVideoShown && controller.subtitleTracks.count == 2 }
        await expect(0, 0, "the next video is in sync")
    }

    /// The next video has other tracks under the same numbers: nothing is shown at the top unless it was asked for.
    func testTheSecondSubtitlesDoNotGoToTheNextVideo() async throws {
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        let controller = player.controller
        player.play(try save(try await TestVideo.make(seconds: 12)), subtitles: [try subtitle("fr", "Bonjour"), try subtitle("en", "Hello")])
        await waitUntil { controller.isVideoShown && controller.subtitleTracks.count == 2 }
        controller.selectSubtitle(id: 1)
        controller.selectSecondSubtitle(id: 2)
        await waitUntil { player.view.mpvProperty("secondary-sid") == "2" }
        XCTAssertEqual(player.view.mpvProperty("secondary-sid"), "2")
        controller.resetForNewItem()
        player.play(try save(try await TestVideo.make(seconds: 12), "next.mp4"), subtitles: [try subtitle("de", "Hallo"), try subtitle("ja", "Konnichiwa")])
        await waitUntil { controller.isVideoShown && controller.subtitleTracks.contains { $0.language == "ja" } }
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(player.view.mpvProperty("secondary-sid"), "no")
        XCTAssertNil(controller.selectedSecondSubtitleId)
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

        // The server numbers its files again: the new one has the address that another one had.
        let known = try subtitle("de", "Guten Tag")
        player.view.show(ExternalSubtitle(url: known.url, title: "new", language: "es"))
        await waitUntil { player.controller.subtitleTracks.count == 3 }
        await waitUntil { player.controller.subtitleTracks.first(where: \.isSelected)?.language == "es" }
        XCTAssertEqual(player.controller.subtitleTracks.first(where: \.isSelected)?.language, "es")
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
        let surround = try save(TestSound.wav(seconds: 8), "surround.wav")
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        player.play(surround)
        await waitUntil { player.controller.audioChannels == "5.1(side)" }
        XCTAssertTrue(player.controller.hasVoiceChannel)
        var settings = defaultSettings()
        settings.nightMode = true
        player.view.setSound(settings, voices: "strong")
        await waitUntil(3) { player.view.mpvProperty("af").contains("pan=5.1(side)") }
        XCTAssertTrue(player.view.mpvProperty("af").contains("+0.45*c2"), player.view.mpvProperty("af"))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNotEqual(player.view.mpvProperty("aid"), "no", "the sound is still there")
        XCTAssertEqual(player.view.mpvProperty("ad-lavc-ac3drc").prefix(1), "1")
        settings.nightMode = false
        player.view.setSound(settings, voices: "off")
        await waitUntil(3) { player.view.mpvProperty("af").isEmpty }
        XCTAssertEqual(player.view.mpvProperty("af"), "")

        // In stereo, nothing brings the voices out: the sound is left alone, and the menu says it.
        player.play(try save(try await TestVideo.make(seconds: 8, sound: true, channels: 2), "stereo.mp4"))
        await waitUntil { player.controller.audioChannels == "stereo" }
        XCTAssertFalse(player.controller.hasVoiceChannel)
        player.view.setSound(settings, voices: "strong")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(player.view.mpvProperty("af"), "")
        settings.nightMode = true
        player.view.setSound(settings, voices: "off")
        await waitUntil(3) { player.view.mpvProperty("af").contains("equalizer") }
        XCTAssertTrue(player.view.mpvProperty("af").contains("equalizer"), "the night mode has something to lower")

        // The next file does not start with a filter made for other channels.
        player.play(try save(try await TestVideo.make(seconds: 4), "silent.mp4"))
        await waitUntil { player.view.mpvProperty("af").isEmpty }
        XCTAssertEqual(player.view.mpvProperty("af"), "")
    }

    /// Voices are chosen for one video: the next one is heard as it was mixed, without waiting for the interface.
    func testTheVoicesDoNotGoToTheNextVideo() async throws {
        let player = RealPlayer(movie: makeItem(id: "one", type: "Movie"))
        defer { player.close() }
        var settings = defaultSettings()
        settings.audioPassthrough = true
        player.play(try save(TestSound.wav(seconds: 8), "one.wav"))
        await waitUntil { player.controller.audioChannels == "5.1(side)" }
        player.controller.voices = "strong"
        player.view.setSound(settings, voices: "strong")
        await waitUntil(3) { player.view.mpvProperty("af").contains("pan") }
        XCTAssertTrue(player.view.mpvProperty("af").contains("pan"))
        XCTAssertEqual(player.view.mpvProperty("audio-spdif"), "", "decoded here, to be changed")

        player.play(try save(TestSound.wav(seconds: 8), "two.wav"), movie: makeItem(id: "two", type: "Movie"))
        XCTAssertEqual(player.view.mpvProperty("audio-spdif"), "ac3,eac3,dts")
        await waitUntil { player.view.mpvProperty("path").hasSuffix("two.wav") && player.controller.audioChannels == "5.1(side)" }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(player.view.mpvProperty("af"), "")
        player.controller.resetForNewItem()
        XCTAssertEqual(player.controller.voices, "off")
    }

    /// What comes out of the player: a tone where the voices are, another where the music is, a third in the bass.
    func testTheVoicesReallyStandOut() throws {
        let file = try save(TestSound.wav(seconds: 2), "tones.wav")
        func levels(_ voices: String, output: String) throws -> (voice: Double, music: Double, bass: Double) {
            let filter = audioFilter(settings: defaultSettings(), voices: voices, channels: "5.1(side)")
            return try TestSound.levels(of: file, filter: filter, output: output, in: folder)
        }
        for (output, light, strong, louder) in [("stereo", 5.0, 10.0, 3.5), ("5.1(side)", 3.5, 8.0, 0.0)] {
            let plain = try levels("off", output: output)
            for (voices, expected) in [("light", light), ("strong", strong)] {
                let changed = try levels(voices, output: output)
                let gain = (changed.voice - changed.music) - (plain.voice - plain.music)
                XCTAssertGreaterThan(gain, expected, "\(voices), \(output): voices over music, in dB")
                XCTAssertGreaterThan(changed.voice, plain.voice - 0.1, "never quieter")
                if voices == "strong" { XCTAssertGreaterThan(changed.voice - plain.voice, louder, "heard at once, even without music") }
            }
        }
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
        await waitUntil { player.view.mpvProperty("pause") == "yes" }
        // The mouse moves just after the pause: the sound does not come back before it is really silent.
        controller.cancelFade()
        XCTAssertTrue(controller.isFadingOut)
        await waitUntil { controller.isPaused }
        XCTAssertTrue(controller.isPaused)
        await waitUntil { controller.notice != nil }
        XCTAssertEqual(controller.volume, 80, "the setting of the user")
        XCTAssertEqual(Double(player.view.mpvProperty("volume")) ?? 0, 80, accuracy: 0.5, "ready for the next time")
    }

    /// Already paused, without the app knowing it yet: the end of the timer must not play the video again.
    func testTheTimerNeverPlaysAPausedVideo() async throws {
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        player.play(try save(try await TestVideo.make(seconds: 8, sound: true)))
        await waitUntil { player.controller.isVideoShown }
        player.controller.fadeOutAndPause(over: 0.2)
        player.view.setProperty("pause", to: "yes")
        await waitUntil { player.controller.notice != nil }
        XCTAssertEqual(player.view.mpvProperty("pause"), "yes")
    }

    /// The menu only offers clearer voices where there is a channel for them.
    func testWhereTheVoicesAre() {
        let controller = PlayerController()
        XCTAssertTrue(controller.hasVoiceChannel, "not known yet")
        for (channels, layout, expected) in [(1, "mono", false), (2, "stereo", false), (3, "2.1", false), (3, "3.0", true), (4, "quad", false),
                                             (6, "5.1(side)", true), (6, "stereo", true), (3, "stereo", true), (8, "7.1", true)] {
            controller.audioTracks = [TrackItem(id: 1, type: "audio", title: "", language: nil, isSelected: true, codec: nil, channels: channels)]
            controller.audioChannels = layout
            XCTAssertEqual(controller.hasVoiceChannel, expected, "\(channels) \(layout)")
        }
    }

    /// Several subtitles of the same language: each one can be told from the others, and chosen.
    func testEachSecondSubtitleHasItsOwnName() {
        let controller = PlayerController()
        func track(_ id: Int, _ language: String, _ title: String = "", codec: String = "subrip", sdh: Bool = false) -> TrackItem {
            TrackItem(id: id, type: "sub", title: title, language: language, isSelected: id == 1, codec: codec, isHearingImpaired: sdh)
        }
        controller.subtitleTracks = [
            track(1, "eng"), track(2, "fre", "Canada"), track(3, "fre", "France"), track(4, "fre", sdh: true), track(5, "fre", "France"),
            track(6, "ger"), track(7, "fre", codec: "hdmv_pgs_subtitle")
        ]
        controller.selectedSubtitleId = 1
        controller.preferredSubtitleLanguages = ["fr"]
        let groups = controller.secondSubtitleGroups
        XCTAssertEqual(groups.map(\.name), ["French", "German"], "neither the one already shown nor the pictures")
        XCTAssertTrue(controller.hasPictureSubtitles)
        XCTAssertEqual(SecondSubtitleText.titles(of: groups[0]).map(\.title), [
            "Full · Canada · SUBRIP", "Full · France · SUBRIP (1)", "Full · France · SUBRIP (2)", "Deaf and hard of hearing · SUBRIP"
        ])
        XCTAssertEqual(SecondSubtitleText.titles(of: groups[0]).map(\.id), [2, 3, 5, 4])
        XCTAssertEqual(SecondSubtitleText.current(5, in: groups), "French · Full · France · SUBRIP (2)")
        XCTAssertEqual(SecondSubtitleText.current(6, in: groups), "German")
        XCTAssertEqual(SecondSubtitleText.current(nil, in: groups), "None")
    }

    /// The sound of another track is not filtered as the one of the former track: with other channels, it would be silent.
    func testTheFilterFollowsTheTrack() async throws {
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        var sound = SettingsStore(dir: AppPaths.supportDirectory.path).load()
        sound.nightMode = true
        player.play(try save(try await TestVideo.make(seconds: 90, sound: true, channels: 6, otherChannels: 1)))
        await waitUntil { player.controller.audioTracks.count == 2 && player.controller.audioChannels == "5.1" }
        player.view.setSound(sound, voices: "strong")
        await waitUntil { player.view.mpvProperty("af").contains("pan") }
        XCTAssertTrue(player.view.mpvProperty("af").contains("pan=5.1"), player.view.mpvProperty("af"))
        for round in 0..<12 {
            let channels = round.isMultiple(of: 2) ? "mono" : "5.1"
            let other = try XCTUnwrap(player.controller.audioTracks.first { !$0.isSelected })
            player.controller.selectAudio(id: other.id)
            // Read again at once: mpv may still give the channels of the former track.
            for _ in 0..<5 { player.view.setProperty("sub-delay", to: "0") }
            await waitUntil {
                player.view.mpvProperty("audio-params/hr-channels") == channels && !player.view.mpvProperty("af").isEmpty
                    && player.controller.audioTracks.first { $0.isSelected }?.id == other.id
            }
            XCTAssertEqual(player.view.mpvProperty("audio-params/hr-channels"), channels)
            XCTAssertEqual(player.view.mpvProperty("af").contains("pan"), channels == "5.1", player.view.mpvProperty("af"))
            XCTAssertTrue(player.view.mpvProperty("af").contains("equalizer"))
        }
    }

    /// The music player stays the same from one song to the next: the end of the timer must not follow.
    func testAnotherSongCancelsTheFade() async throws {
        let player = RealPlayer(movie: makeItem(id: "song", type: "Audio"))
        defer { player.close() }
        player.play(try save(try await TestVideo.make(seconds: 8, sound: true)))
        await waitUntil { player.controller.duration > 0 && player.told.starts == 1 }
        player.controller.fadeOutAndPause(over: 1)
        try await Task.sleep(nanoseconds: 300_000_000)
        player.controller.resetForNewItem()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(player.view.mpvProperty("pause"), "no")
        XCTAssertEqual(Double(player.view.mpvProperty("volume")) ?? 0, 100, accuracy: 0.5)
    }

    func testTheEndsOfTheTimer() async throws {
        let timer = SleepTimer()
        var ends = 0
        timer.onEnd = { _ in ends += 1 }
        var starts = 0
        timer.onStart = { starts += 1 }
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
        timer.start(.end)
        XCTAssertNil(timer.endsAt)
        XCTAssertTrue(timer.itemFinished())
        XCTAssertFalse(timer.itemFinished(), "only this one")

        timer.start(.end)
        timer.positionChanged(to: 100, chapter: 1)
        timer.positionChanged(to: 900, chapter: 4) // the user goes to another chapter
        timer.positionChanged(to: 901, chapter: 4)
        XCTAssertEqual(ends, 1)
        timer.positionChanged(to: 902, chapter: 5)
        XCTAssertEqual(ends, 2)
        XCTAssertEqual(timer.choice, .off)

        // Another book, opened a little further than the first one was: not the end of its chapter.
        timer.start(.end)
        timer.positionChanged(to: 100, chapter: 1)
        timer.itemChanged()
        timer.positionChanged(to: 102, chapter: 2)
        XCTAssertEqual(ends, 2)
        XCTAssertEqual(timer.choice, .end)
        timer.start(.off)
        XCTAssertEqual(starts, 6, "someone is there: what was ending goes on")
    }

    /// mpv pauses at the end of a file. The next one must not start paused, and a pause lets the screen turn off.
    func testTheNextVideoPlaysAfterTheEndOfTheFormerOne() async throws {
        let player = RealPlayer(movie: makeItem(id: "film", type: "Movie"))
        defer { player.close() }
        player.play(try save(try await TestVideo.make(seconds: 1, sound: true)))
        await waitUntil { player.view.mpvProperty("eof-reached") == "yes" && player.controller.isPaused }
        XCTAssertTrue(player.controller.isPaused, "at the end")
        XCTAssertFalse(player.view.keepsScreenOn)
        player.controller.resetForNewItem()
        player.play(try save(try await TestVideo.make(seconds: 8, sound: true), "next.mp4"), movie: makeItem(id: "next", type: "Movie"))
        await waitUntil { player.controller.isVideoShown && player.controller.currentTime > 0.5 }
        XCTAssertEqual(player.view.mpvProperty("pause"), "no")
        XCTAssertGreaterThan(player.controller.currentTime, 0.5, "it plays")
        XCTAssertTrue(player.view.keepsScreenOn)
    }

    // MARK: Are you still watching?

    /// The whole player, with its window: episodes that follow one another while nobody touches anything.
    func testTheQuestionComesAfterFourEpisodes() async throws {
        try skipOnCI("needs the window of the player")
        let video = try await TestVideo.make(seconds: 1)
        let server = try await MockHttpServer.start(handler: { request in
            guard request.contains("/Shows/show/Episodes") else { return (200, #"{"Items":[],"TotalRecordCount":0}"#) }
            let items = (1...8).map { #"{"Id":"e\#($0)","Name":"\#($0)","Type":"Episode","SeriesId":"show","SeriesName":"Show","IndexNumber":\#($0),"ParentIndexNumber":1}"# }
            return (200, #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":8}"#)
        }, file: { $0.contains("/Videos/") ? video : nil })
        defer { server.stop() }
        let model = makeLibraryModel(server: server, tempDir: folder)
        let saved = model.settings.values
        defer { model.settings.values = saved }
        model.settings.values.autoPlayNext = true
        model.settings.values.askStillWatchingAfter = 4
        let host = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 700, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        let window = PlayerWindowController()
        window.hostWindow = host
        defer { model.playback = nil; window.close(); host.close() }

        var first = makeItem(id: "e1", type: "Episode")
        (first.seriesId, first.seriesName, first.indexNumber, first.parentIndexNumber) = ("show", "Show", 1, 1)
        model.play(first)
        var seen: [String] = []
        func follow(until condition: () -> Bool) async {
            await waitUntil(40) {
                if let id = model.playback?.movie.id, id != seen.last { seen.append(id); window.show(model: model) }
                return condition()
            }
        }
        await follow { model.isAskingStillWatching }
        XCTAssertTrue(model.isAskingStillWatching)
        XCTAssertEqual(seen, ["e1", "e2", "e3", "e4", "e5"], "the one chosen, then four by themselves")
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(model.playback?.movie.id, "e5", "nothing starts without an answer")

        // Space answers "yes": the series goes on, and the count starts again.
        let playerWindow = try XCTUnwrap(window.window)
        let key = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: playerWindow.windowNumber,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
        ))
        NSApp.sendEvent(key)
        XCTAssertFalse(model.isAskingStillWatching)
        await follow { seen.last == "e7" }
        XCTAssertEqual(seen.suffix(2), ["e6", "e7"])
        XCTAssertFalse(model.isAskingStillWatching)
    }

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

        // The timer ended just before the end of the video: the next one does not start with the sound going down.
        let controller = PlayerController()
        model.videoController = controller
        controller.fadeOutAndPause(over: 5)
        XCTAssertTrue(controller.isFadingOut)
        model.playbackFinished()
        XCTAssertEqual(model.playback?.movie.id, "f3")
        XCTAssertFalse(controller.isFadingOut)

        // Answered from the menu bar or with a media key, as in the window: it goes on, and the count starts again.
        for goesOn in [true, false] {
            model.startedAlone = 2
            model.isAskingStillWatching = true
            let playing = model.playback?.movie.id
            var acted = 0
            model.command(goesOn: goesOn) { _ in acted += 1 }
            XCTAssertEqual(model.startedAlone, 0)
            XCTAssertEqual(acted, goesOn ? 0 : 1, "an answer does nothing else")
            XCTAssertEqual(model.playback?.movie.id != playing, goesOn)
            XCTAssertEqual(model.isAskingStillWatching, !goesOn)
            model.isAskingStillWatching = false
        }
        model.playList(films, startingAt: 3)

        // Someone touches the player from time to time: never asked.
        for _ in 0..<3 {
            model.userIsWatching()
            model.playbackFinished()
        }
        XCTAssertFalse(model.isAskingStillWatching)
        XCTAssertEqual(model.playback?.movie.id, "f6")
        model.sleepTimer.start(.end)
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
