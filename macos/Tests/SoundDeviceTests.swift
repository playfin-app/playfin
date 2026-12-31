import CoreAudio
import os
import XCTest
@testable import Playfin

/// Headphones that come and go while the app is open.
@MainActor
final class SoundDeviceTests: AppTestCase {
    /// A device that only this process sees: the sound of the Mac does not move.
    private func aDeviceComesAndGoes() async throws {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Playfin tests", kAudioAggregateDeviceUIDKey: "com.playfin.tests.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1
        ]
        var device = AudioObjectID(kAudioObjectUnknown)
        XCTAssertEqual(AudioHardwareCreateAggregateDevice(description as CFDictionary, &device), noErr)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(AudioHardwareDestroyAggregateDevice(device), noErr)
        try await Task.sleep(nanoseconds: 150_000_000)
    }

    private func video(channels: Int, seconds: Int = 2) async throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jn-device-\(UUID().uuidString).mp4")
        try await TestVideo.make(seconds: seconds, sound: true, channels: channels).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    /// With a mono track, mpv leaves CoreAudio for AVFoundation. What it had asked CoreAudio must not be called any more:
    /// the app closed by itself at the next device, sometimes long after the video.
    func testADeviceThatComesAfterAMonoVideoDoesNotCloseTheApp() async throws {
        try skipOnCI("no sound device")
        let told = OSAllocatedUnfairLock(initialState: 0)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, nil) { _, _ in told.withLock { $0 += 1 } }
        let file = try await video(channels: 1)
        for _ in 0..<3 {
            let player = RealPlayer(movie: makeItem(id: "m", type: "Movie"))
            player.play(file)
            await waitUntil { !player.view.mpvProperty("current-ao").isEmpty }
            XCTAssertFalse(player.view.mpvProperty("current-ao").isEmpty)
            try await aDeviceComesAndGoes()
            player.close()
            try await aDeviceComesAndGoes()
        }
        XCTAssertGreaterThanOrEqual(told.withLock { $0 }, 6, "macOS did announce the devices")
    }

    /// The sound goes to the new device without moving the video, nor starting it again when it is paused.
    func testTheSoundIsOpenedAgainForAnotherDevice() async throws {
        try skipOnCI("no sound device")
        let player = RealPlayer(movie: makeItem(id: "m", type: "Movie"))
        defer { player.close() }
        player.play(try await video(channels: 2, seconds: 20))
        await waitUntil { !player.view.mpvProperty("current-ao").isEmpty && (Double(player.view.mpvProperty("time-pos")) ?? 0) > 0.5 }

        func openAgain() async -> Bool {
            NotificationCenter.default.post(name: SoundDevice.changed, object: nil)
            var wasClosed = false
            let end = Date().addingTimeInterval(1)
            while Date() < end {
                if player.view.mpvProperty("current-ao").isEmpty { wasClosed = true } else if wasClosed { return true }
                await Task.yield()
            }
            return false
        }
        let reopened = await openAgain()
        XCTAssertTrue(reopened, "closed, then opened again")
        let place = Double(player.view.mpvProperty("time-pos")) ?? 0
        await waitUntil { (Double(player.view.mpvProperty("time-pos")) ?? 0) > place + 0.5 }
        XCTAssertGreaterThan(Double(player.view.mpvProperty("time-pos")) ?? 0, place + 0.5, "it goes on")
        XCTAssertLessThan(Double(player.view.mpvProperty("time-pos")) ?? 99, place + 3)

        player.controller.togglePlayPause()
        await waitUntil { player.view.mpvProperty("pause") == "yes" }
        let pausedAt = Double(player.view.mpvProperty("time-pos")) ?? 0
        NotificationCenter.default.post(name: SoundDevice.changed, object: nil)
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(player.view.mpvProperty("pause"), "yes")
        XCTAssertEqual(Double(player.view.mpvProperty("time-pos")) ?? 0, pausedAt, accuracy: 0.15)
    }

    /// One change, one reopening: macOS often says the same thing twice, and nothing can be opened without a device.
    func testOnlyARealChangeIsTold() {
        let told = OSAllocatedUnfairLock(initialState: 0)
        let observer = NotificationCenter.default.addObserver(forName: SoundDevice.changed, object: nil, queue: nil) { _ in
            told.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        SoundDevice.watch()
        let now = SoundDevice.output()
        SoundDevice.outputMayHaveChanged(to: 999_001)
        SoundDevice.outputMayHaveChanged(to: 999_001)
        SoundDevice.outputMayHaveChanged(to: AudioObjectID(kAudioObjectUnknown))
        XCTAssertEqual(told.withLock { $0 }, 1)
        SoundDevice.outputMayHaveChanged(to: now)
    }
}
