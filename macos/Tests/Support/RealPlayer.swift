import AppKit
import AVFoundation
import XCTest
@testable import Playfin

/// Small video files made by macOS, for the tests with the real player.
enum TestVideo {
    /// `sound`: with a silent AAC track. `otherChannels`: and another one, with these channels.
    static func make(seconds: Int, sound: Bool = false, channels: Int = 1, otherChannels: Int? = nil, soundSeconds: Int? = nil) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jn-conv-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        let audios = (sound ? [channels] + [otherChannels].compactMap { $0 } : []).map { count -> (Int, AVAssetWriterInput) in
            var settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: count, AVEncoderBitRateKey: 64_000 * count
            ]
            if count == 6 {
                var layout = AudioChannelLayout()
                layout.mChannelLayoutTag = kAudioChannelLayoutTag_MPEG_5_1_D
                settings[AVChannelLayoutKey] = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
            }
            return (count, AVAssetWriterInput(mediaType: .audio, outputSettings: settings))
        }
        for (_, audio) in audios { writer.add(audio) }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for (count, audio) in audios {
            XCTAssertTrue(audio.append(try silence(seconds: soundSeconds ?? seconds, channels: count)))
            audio.markAsFinished()
        }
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

    private static func silence(seconds: Int, channels: Int) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(channels == 6
            ? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_D).map { AVAudioFormat(standardFormatWithSampleRate: 44_100, channelLayout: $0) }
            : AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: AVAudioChannelCount(channels)))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * 44_100)))
        pcm.frameLength = pcm.frameCapacity
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format.formatDescription, sampleCount: CMItemCount(pcm.frameLength),
            presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample
        )
        let buffer = try XCTUnwrap(sample)
        CMSampleBufferSetDataBufferFromAudioBufferList(
            buffer, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList
        )
        return buffer
    }
}

/// The real player in a window, without the rest of the app.
@MainActor
final class RealPlayer {
    /// What the view tells the app.
    final class Told {
        var starts = 0, stops = 0, closes = 0
        var problems: [PlaybackProblem] = []
    }

    let view = MPVNSView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
    let controller = PlayerController()
    let told = Told()
    private let window: NSWindow
    private let movie: Movie

    /// `converts`: the app has another stream to offer when a file cannot be played.
    init(converts: Bool = false, movie: Movie) {
        self.movie = movie
        view.controller = controller
        controller.engine = view
        window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFront(nil)
        view.onStart = { [told] _ in told.starts += 1 }
        view.onStop = { [told] _ in told.stops += 1 }
        view.onClose = { [told] in told.closes += 1 }
        view.onUnplayable = { [told] problem, _ in told.problems.append(problem); return converts }
    }

    func play(_ file: URL, subtitles: [ExternalSubtitle] = [], tracks: TrackPreference? = nil, movie other: Movie? = nil, volumeGain: Double = 0) {
        let movie = other ?? movie
        let playback = Playback(
            movie: movie, url: file.path, httpHeader: "", startSeconds: 0, subtitles: subtitles, initialTracks: tracks,
            volumeGain: volumeGain
        )
        view.play(playback)
        controller.prepare(for: playback)
    }

    func close() {
        view.destroy()
        window.close()
    }
}
