import Foundation
import Libmpv
import XCTest

/// Sounds in 5.1 made here, and what the player makes of them.
enum TestSound {
    /// Tones of the sides (music), of the centre (voices) and of the bass, in hertz.
    private static let (music, voice, bass) = (300.0, 700.0, 50.0)
    private static let rate = 48_000

    /// Left, right, centre, bass and sides: what films use, "5.1(side)" for mpv.
    static func wav(seconds: Int) -> Data {
        let tones = [music, music, voice, bass, music, music]
        var data = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let size = rate * seconds * tones.count * 2
        data.append(Data("RIFF".utf8)); add(UInt32(60 + size)); data.append(Data("WAVEfmt ".utf8)); add(UInt32(40))
        add(UInt16(0xFFFE)); add(UInt16(tones.count)); add(UInt32(rate)); add(UInt32(rate * tones.count * 2)); add(UInt16(tones.count * 2)); add(UInt16(16))
        // Extension: 16 real bits, the places of the speakers, then "PCM".
        add(UInt16(22)); add(UInt16(16)); add(UInt32(0x60F)); add(UInt16(1))
        data.append(contentsOf: [0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71])
        data.append(Data("data".utf8)); add(UInt32(size))
        // One second, repeated: the tones are whole numbers of hertz.
        var second = Data(capacity: rate * tones.count * 2)
        for frame in 0..<rate {
            for tone in tones {
                let value = Int16(sin(2 * .pi * tone * Double(frame) / Double(rate)) * 3_000)
                withUnsafeBytes(of: value.littleEndian) { second.append(contentsOf: $0) }
            }
        }
        for _ in 0..<seconds { data.append(second) }
        return data
    }

    /// Level of each tone (dB), all the speakers together, once played by mpv with this filter.
    static func levels(
        of file: URL, filter: String, output: String, in folder: URL
    ) throws -> (voice: Double, music: Double, bass: Double) {
        let result = folder.appendingPathComponent("\(UUID().uuidString).raw")
        let mpv = try XCTUnwrap(mpv_create())
        for (name, value) in [
            ("config", "no"), ("vo", "null"), ("ao", "pcm"), ("ao-pcm-file", result.path), ("ao-pcm-waveheader", "no"),
            ("audio-format", "float"), ("audio-channels", output), ("af", filter)
        ] { XCTAssertGreaterThanOrEqual(mpv_set_option_string(mpv, name, value), 0, name) }
        mpv_initialize(mpv)
        "loadfile".withCString { command in
            file.path.withCString { path in
                var arguments: [UnsafePointer<CChar>?] = [command, path, nil]
                _ = mpv_command(mpv, &arguments)
            }
        }
        let end = Date().addingTimeInterval(15)
        while Date() < end, let event = mpv_wait_event(mpv, 1), event.pointee.event_id != MPV_EVENT_END_FILE {}
        mpv_terminate_destroy(mpv)
        let samples = try Data(contentsOf: result).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let channels = output == "stereo" ? 2 : 6
        XCTAssertGreaterThan(samples.count, rate * channels, "one second at least")

        func level(_ tone: Double) -> Double {
            let power = (0..<channels).map { channel -> Double in
                // A whole second in the middle: no leak from one tone to another.
                let first = rate / 4
                var (re, im) = (0.0, 0.0)
                for frame in 0..<rate {
                    let (value, angle) = (Double(samples[(first + frame) * channels + channel]), 2 * Double.pi * tone * Double(frame) / Double(rate))
                    re += value * cos(angle)
                    im += value * sin(angle)
                }
                return (re * re + im * im) / Double(rate * rate)
            }
            return 10 * log10(power.reduce(0, +) + 1e-15)
        }
        return (level(voice), level(music), level(bass))
    }
}
