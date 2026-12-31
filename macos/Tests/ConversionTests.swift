import AppKit
import AVFoundation
import os
import SwiftUI
import XCTest
@testable import Playfin

/// Player engine that only notes what it is asked.
@MainActor
private final class RecordingEngine: PlayerEngine {
    var seeks: [Double] = []
    var chapterJumps: [Int] = []
    func togglePause() {}
    func seek(relative seconds: Double) {}
    func seek(absolute seconds: Double) { seeks.append(seconds) }
    func setVolume(_ volume: Double) {}
    func toggleMute() {}
    func setSpeed(_ speed: Double) {}
    func selectAudio(id: Int) {}
    func selectSubtitle(id: Int?) {}
    func setAspectRatio(_ ratio: String) {}
    func setPanScan(_ value: Double) {}
    func jumpToChapter(_ index: Int) { chapterJumps.append(index) }
    func setSubtitlePosition(_ percent: Double) {}
    func setRenderingSuspended(_ suspended: Bool) {}
    func setProperty(_ name: String, to value: String) {}
    var hostWindow: NSWindow? { nil }
}

/// Conversion by the server, for what the player cannot read or a slow connection.
final class ConversionTests: AppTestCase {
    private static let sources = #"""
    {"Items":[{"Id":"film","MediaSources":[{"Id":"film","Container":"mkv","MediaStreams":[
      {"Type":"Video","Index":0,"Codec":"odd"},
      {"Type":"Audio","Index":1,"Codec":"aac","Language":"eng","IsDefault":true},
      {"Type":"Audio","Index":2,"Codec":"aac","Language":"fre"},
      {"Type":"Subtitle","Index":3,"Codec":"subrip","Language":"fre"}]}]}]}
    """#

    private static func converted(_ session: String, reasons: String = "DirectPlayError", audio: Int = 1) -> String {
        #"""
        {"PlaySessionId":"\#(session)","MediaSources":[{"Id":"film","SupportsDirectPlay":false,"SupportsTranscoding":true,
          "DefaultAudioStreamIndex":\#(audio),"TranscodingUrl":"/videos/film/master.m3u8?PlaySessionId=\#(session)&TranscodeReasons=\#(reasons)",
          "MediaStreams":[{"Type":"Subtitle","Language":"fre","DisplayTitle":"French","DeliveryMethod":"External","DeliveryUrl":"/Videos/film/film/Subtitles/3/0/Stream.srt"}]}]}
        """#
    }
    private static let direct = #"{"PlaySessionId":"d","MediaSources":[{"Id":"film","SupportsDirectPlay":true}]}"#
    private static let refused = #"{"PlaySessionId":"r","MediaSources":[{"Id":"film","SupportsTranscoding":false}]}"#

    private typealias Requests = OSAllocatedUnfairLock<[String]>

    /// `answers`: what the server says to each negotiation, in order (the last one is repeated).
    @MainActor
    private func makeModel(answers: [String], file: (@Sendable (String) -> Data?)? = nil) async throws -> (AppModel, Requests, () -> Void) {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-conv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let requests = Requests(initialState: [])
        let server = try await MockHttpServer.start(handler: { request in
            let count = requests.withLock { list in
                list.append(request)
                return list.filter { $0.contains("/PlaybackInfo") }.count
            }
            let line = request.components(separatedBy: "\r\n").first ?? ""
            if line.contains("/PlaybackInfo") { return (200, answers[min(count, answers.count) - 1]) }
            if line.contains("fields=MediaSources") { return (200, Self.sources) }
            if line.contains("fields=Chapters") {
                return (200, #"{"Items":[{"Id":"film","Chapters":[{"Name":"Opening","StartPositionTicks":0},{"StartPositionTicks":6000000000}]}]}"#)
            }
            if line.hasPrefix("POST") || line.hasPrefix("DELETE") { return (204, "") }
            return (200, #"{"Items":[],"TotalRecordCount":0}"#)
        }, file: file)
        return (makeLibraryModel(server: server, tempDir: tempDir), requests, {
            server.stop()
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    @MainActor
    private func waitUntil(_ seconds: Double = 3, _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// JSON body of the negotiations sent so far.
    private func negotiations(_ requests: Requests) -> [[String: Any]] {
        requests.withLock { $0 }.filter { $0.contains("/PlaybackInfo") }.compactMap { request in
            let body = request.components(separatedBy: "\r\n\r\n").dropFirst().joined()
            return (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        }
    }

    // MARK: A file the player cannot read

    @MainActor
    func testAnUnreadableVideoIsConvertedThenConvertedAgainEntirely() async throws {
        let (model, requests, stop) = try await makeModel(answers: [Self.converted("s1"), Self.converted("s2", reasons: "VideoCodecNotSupported")])
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"))
        let first = try XCTUnwrap(model.playback)
        XCTAssertTrue(model.recover(from: .cannotOpen, of: first, at: 42))
        XCTAssertTrue(model.isConverting)
        await waitUntil { model.playback?.conversion != nil }

        let light = try XCTUnwrap(model.playback)
        XCTAssertFalse(model.isConverting)
        XCTAssertEqual(light.startSeconds, 42)
        XCTAssertEqual(light.conversion?.method, .directStream)
        XCTAssertEqual(light.subtitles.map(\.language), ["fre"])
        XCTAssertEqual(light.target.sessionId, "s1")
        XCTAssertEqual(light.target.method, .directStream)
        XCTAssertFalse(model.recover(from: .cannotOpen, of: first, at: 42), "the first player no longer counts")

        XCTAssertTrue(model.recover(from: .cannotOpen, of: light, at: 42))
        await waitUntil { model.playback?.conversion?.sessionId == "s2" }
        let full = try XCTUnwrap(model.playback)
        XCTAssertEqual(full.conversion?.method, .transcode)
        XCTAssertFalse(model.recover(from: .cannotOpen, of: full, at: 42), "nothing more to try")

        let sent = negotiations(requests)
        XCTAssertEqual(sent.map { $0["EnableDirectPlay"] as? Bool }, [false, false])
        XCTAssertEqual(sent.map { $0["AllowVideoStreamCopy"] as? Bool }, [true, false])
        // The abandoned stream is ended on the server.
        await waitUntil { requests.withLock { $0.contains { $0.hasPrefix("DELETE /Videos/ActiveEncodings") && $0.contains("playSessionId=s1") } } }
        XCTAssertTrue(requests.withLock { $0.contains { $0.contains("playSessionId=s1") } })
    }

    @MainActor
    func testARefusedConversionClosesThePlayerAndSaysWhy() async throws {
        let (model, _, stop) = try await makeModel(answers: [Self.refused])
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"))
        XCTAssertTrue(model.recover(from: .cannotOpen, of: try XCTUnwrap(model.playback), at: 0))
        await waitUntil { model.offlineAlertMessage != nil }
        XCTAssertNil(model.playback)
        XCTAssertEqual(model.offlineAlertMessage, "The server does not allow this account to convert videos.")
    }

    /// No sound output on the Mac: the file is fine, converting it would change nothing.
    @MainActor
    func testAReadableSoundIsNotConverted() async throws {
        let (model, _, stop) = try await makeModel(answers: [Self.converted("s1")])
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"))
        let playback = try XCTUnwrap(model.playback)
        let info = { (codec: String) in
            MediaInfo(container: "mkv", videoCodec: "h264", width: 1, height: 1, videoRange: nil,
                      audio: [StreamInfo(codec: codec, language: nil, channels: 2, isDefault: true, isExternal: false, title: nil)], subtitles: [])
        }
        func version(_ codec: String) -> MediaVersion {
            MediaVersion(id: "film", name: nil, sizeBytes: nil, bitrate: nil, runTimeTicks: nil, info: info(codec))
        }
        model.mediaVersionsCache["film"] = [version("aac")]
        XCTAssertFalse(model.recover(from: .noSound, of: playback, at: 0))
        model.mediaVersionsCache["film"] = [version("ac4")]
        XCTAssertTrue(model.recover(from: .noSound, of: playback, at: 0))
    }

    @MainActor
    func testClosingThePlayerForgetsTheAnswer() async throws {
        let (model, requests, stop) = try await makeModel(answers: [Self.converted("s1")])
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"))
        _ = model.recover(from: .cannotOpen, of: try XCTUnwrap(model.playback), at: 0)
        model.playback = nil
        XCTAssertFalse(model.isConverting)
        await waitUntil(0.5) { !negotiations(requests).isEmpty }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(model.playback, "the player does not open again by itself")
        XCTAssertNil(model.offlineAlertMessage)
    }

    // MARK: Quality

    /// Kept for the following videos, a low quality was easily forgotten.
    @MainActor
    func testAQualityOnlyCountsForTheVideoItWasChosenFor() async throws {
        let (model, requests, stop) = try await makeModel(answers: [Self.converted("s1", reasons: "ContainerBitrateExceedsLimit")])
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"))
        model.changeQuality(.medium, of: try XCTUnwrap(model.playback), at: 100, tracks: TrackPreference(audioLanguage: "fr"))
        await waitUntil { model.playback?.conversion != nil }
        XCTAssertEqual(model.playback?.startSeconds, 100)
        XCTAssertEqual(model.playback?.conversion?.method, .transcode)
        XCTAssertEqual(model.streamingQuality, .medium)

        for id in ["other", "film"] { // another film, then the same one again
            model.play(makeItem(id: id, type: "Movie"))
            XCTAssertEqual(model.streamingQuality, .original)
            XCTAssertNil(model.playback?.conversion)
            XCTAssertTrue(try XCTUnwrap(model.playback).url.contains("/Videos/\(id)/stream"))
        }
        let sent = negotiations(requests)
        XCTAssertEqual(sent.count, 1, "the server is only asked for the first one")
        XCTAssertEqual(sent.first?["MaxStreamingBitrate"] as? Int, 4_000_000)
        XCTAssertEqual(sent.first?["AudioStreamIndex"] as? Int, 2, "the French track being listened to")
    }

    /// A light file: the server says it fits the quality, it is played as it is.
    @MainActor
    func testALightFileIsNotConverted() async throws {
        let (model, requests, stop) = try await makeModel(answers: [Self.direct])
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"))
        model.changeQuality(.high, of: try XCTUnwrap(model.playback), at: 7, tracks: TrackPreference())
        await waitUntil { !model.isConverting }
        XCTAssertNil(model.playback?.conversion)
        XCTAssertEqual(model.streamingQuality, .high)
        XCTAssertEqual(negotiations(requests).last?["EnableDirectPlay"] as? Bool, true)
    }

    // MARK: Chapters

    /// A converted stream has no chapter: the player keeps those of the file.
    @MainActor
    func testTheChaptersSurviveAConversion() async throws {
        let (model, _, stop) = try await makeModel(answers: [Self.converted("s1")])
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"))
        _ = model.recover(from: .cannotOpen, of: try XCTUnwrap(model.playback), at: 0)
        await waitUntil { model.playback?.conversion != nil }
        let converted = try XCTUnwrap(model.playback)
        XCTAssertEqual(converted.conversion?.chapters.map(\.title), ["Opening", "Chapter 2"], "read on the server")
        XCTAssertEqual(converted.conversion?.chapters.map(\.timeSeconds), [0, 600])

        // Converted from the start: the server's list, that the empty one of the stream does not erase.
        let engine = RecordingEngine()
        let controller = PlayerController()
        controller.engine = engine
        controller.duration = 5000
        controller.prepare(for: converted)
        controller.receiveChapters([])
        XCTAssertEqual(controller.chapters.count, 2)
        controller.jumpToChapter(1)
        XCTAssertEqual(engine.seeks, [600], "mpv does not know these chapters: a jump to their time")
        XCTAssertTrue(engine.chapterJumps.isEmpty)

        // Converted on the way: those already read in the file stay, exactly the same.
        let own = [ChapterItem(index: 0, title: "A", timeSeconds: 0), ChapterItem(index: 1, title: "B", timeSeconds: 42)]
        let other = PlayerController()
        other.receiveChapters(own)
        other.prepare(for: converted)
        other.receiveChapters([])
        XCTAssertEqual(other.chapters, own)

        // Back to the file: mpv's list counts again.
        other.engine = engine
        other.prepare(for: Playback(movie: converted.movie, url: "http://x", httpHeader: "", startSeconds: 0, subtitles: []))
        other.receiveChapters(own)
        other.jumpToChapter(1)
        XCTAssertEqual(engine.chapterJumps, [1])
    }

    @MainActor
    func testARefusedQualityLeavesTheVideoAsItWas() async throws {
        let (model, _, stop) = try await makeModel(answers: [Self.refused])
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"))
        let before = try XCTUnwrap(model.playback).url
        model.changeQuality(.low, of: try XCTUnwrap(model.playback), at: 5, tracks: TrackPreference())
        await waitUntil { model.offlineAlertMessage != nil }
        XCTAssertEqual(model.playback?.url, before)
        XCTAssertEqual(model.streamingQuality, .original)
    }

    @MainActor
    func testAnotherSoundTrackAsksForAnotherStream() async throws {
        let (model, requests, stop) = try await makeModel(answers: [Self.converted("s1"), Self.converted("s2")])
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"))
        _ = model.recover(from: .noPicture, of: try XCTUnwrap(model.playback), at: 0)
        await waitUntil { model.playback?.conversion != nil }
        let current = try XCTUnwrap(model.playback)
        XCTAssertEqual(current.conversion?.audioTracks.map(\.id), [1, 2], "every track of the file is offered")

        let controller = PlayerController()
        controller.prepare(for: current)
        controller.onSelectServerAudio = { model.changeConvertedAudio(to: $0, of: current, at: 30, tracks: controller.currentTracks) }
        let other = try XCTUnwrap(current.conversion?.audioTracks.first { !$0.isSelected })
        controller.selectAudio(id: other.id)
        XCTAssertEqual(controller.currentTracks.audioLanguage, TrackGrouping.languageCode(other.language))
        await waitUntil { model.playback?.conversion?.sessionId == "s2" }
        XCTAssertEqual(negotiations(requests).last?["AudioStreamIndex"] as? Int, other.id)
        XCTAssertEqual(model.playback?.conversion?.audioTracks.first(where: \.isSelected)?.id, other.id)
        XCTAssertEqual(model.playback?.startSeconds, 30)
    }

    // MARK: Tracks

    func testTracksFollowTheSameRulesAsDirectPlay() {
        let audio = [
            TrackItem(id: 1, type: "audio", title: "", language: "eng", isSelected: false),
            TrackItem(id: 2, type: "audio", title: "Commentary", language: "fre", isSelected: false),
            TrackItem(id: 3, type: "audio", title: "", language: "fre", isSelected: false)
        ]
        XCTAssertEqual(ConversionTracks.audio(audio, preference: nil, languages: ["fr", "en"]), 3, "the main track, not the commentary")
        XCTAssertEqual(ConversionTracks.audio(audio, preference: TrackPreference(audioLanguage: "en"), languages: ["fr"]), 1)
        XCTAssertNil(ConversionTracks.audio(audio, preference: nil, languages: ["ja"]), "the server chooses")

        let subtitles = [TrackItem(id: 4, type: "sub", title: "", language: "fre", isSelected: false)]
        XCTAssertEqual(ConversionTracks.subtitles(subtitles, languages: ["fr"], audioLanguage: "eng")?.subtitleLanguage, "fr")
        XCTAssertNil(ConversionTracks.subtitles(subtitles, languages: ["fr"], audioLanguage: "fra"), "a French film needs no French subtitles")
        XCTAssertNil(ConversionTracks.subtitles(subtitles, languages: ["de"], audioLanguage: "eng"))
    }

    // MARK: With the real player

    private static func video(seconds: Int) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jn-conv-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32ARGB, nil, &buffer)
        let pixels = try XCTUnwrap(buffer)
        for frame in 0..<(seconds * 10) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return try Data(contentsOf: url)
    }

    /// The whole path, with mpv: a file it cannot open, then the converted stream, from the same position.
    @MainActor
    func testThePlayerGoesFromAnUnreadableFileToTheConvertedStream() async throws {
        let good = try await Self.video(seconds: 8)
        let broken = Data(repeating: 0x5A, count: 60_000)
        let (model, requests, stop) = try await makeModel(answers: [Self.converted("s1")], file: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            if line.contains("/Videos/film/stream") { return broken }
            return line.contains("/videos/film/master.m3u8") ? good : nil
        })
        defer { stop() }
        model.play(makeItem(id: "film", type: "Movie"), startSeconds: 4)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 450), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PlayerWindowContent().environment(model))
        window.orderFront(nil)
        defer { window.close() }

        let started: @MainActor () -> [String] = { requests.withLock { $0.filter { $0.hasPrefix("POST /Sessions/Playing ") } } }
        await waitUntil(15) { !started().isEmpty }
        XCTAssertNil(model.offlineAlertMessage)
        XCTAssertEqual(model.playback?.conversion?.sessionId, "s1")
        let report = try XCTUnwrap(started().first)
        XCTAssertTrue(report.contains(#""PlaySessionId":"s1""#), report)
        XCTAssertTrue(report.contains(#""PositionTicks":40000000"#), "same position: \(report)")
        XCTAssertFalse(requests.withLock { $0.contains { $0.hasPrefix("POST /Sessions/Playing/Stopped") } }, "the file never seen reports nothing")
        model.playback = nil
        await waitUntil { requests.withLock { $0.contains { $0.hasPrefix("POST /Sessions/Playing/Stopped") } } }
        let stopped = requests.withLock { $0.first { $0.hasPrefix("POST /Sessions/Playing/Stopped") } }
        XCTAssertTrue(try XCTUnwrap(stopped).contains(#""PlaySessionId":"s1""#), "it ends the conversion")
    }
}
