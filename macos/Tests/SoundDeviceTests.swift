import CoreAudio
import os
import XCTest
@testable import Playfin

/// Calls received by the two listeners of `testOnlyTheFaultyListenerIsStopped` (a C function captures nothing).
private let faultyCalls = OSAllocatedUnfairLock(initialState: 0)
private let otherCalls = OSAllocatedUnfairLock(initialState: 0)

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

    /// Longer than what is read ahead. CoreAudio refuses some devices (headphones on a dock): mpv then goes through AVFoundation,
    /// which takes four seconds of sound at once. With a shorter video, all the sound is read as soon as it starts.
    private static let length = 8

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

    /// At its end, a video is still there: it must not end a second time (the next episode would be skipped).
    func testAnotherDeviceAtTheEndOfAVideo() async throws {
        try skipOnCI("no sound device")
        let player = RealPlayer(movie: makeItem(id: "m", type: "Movie"))
        defer { player.close() }
        var ends = 0
        player.view.onFinished = { ends += 1 }
        player.play(try await video(channels: 2, seconds: Self.length)) // the last second is too late to open the sound again
        await waitUntil(20) { ends == 1 }
        try await Task.sleep(nanoseconds: 300_000_000)
        for _ in 0..<3 {
            NotificationCenter.default.post(name: SoundDevice.changed, object: nil)
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        XCTAssertEqual(ends, 1)
        XCTAssertEqual(player.view.mpvProperty("eof-reached"), "yes", "mpv forgets it when its sound is opened again")
        XCTAssertEqual(player.view.mpvProperty("pause"), "yes")

        // Played again: in the new device, to its end, once more.
        let changes = player.view.soundChanges
        player.view.replay(from: 0)
        await waitUntil { player.view.soundChanges >= changes + 2 }
        XCTAssertGreaterThanOrEqual(player.view.soundChanges, changes + 2, "the sound is closed, then opened again now")
        await waitUntil(20) { ends == 2 }
        // What the player is doing, if it does not get there.
        let names = ["time-pos", "pause", "eof-reached", "current-ao", "core-idle", "seeking"]
        XCTAssertEqual(ends, 2, names.map { "\($0)=\(player.view.mpvProperty($0))" }.joined(separator: " "))
        XCTAssertFalse(player.view.mpvProperty("current-ao").isEmpty)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(ends, 2)
    }

    /// Close to the end, mpv has read all the sound before the picture is back: opening the sound again right then froze it, or
    /// kept it just before the end (the next episode would not start).
    func testAnotherDeviceDuringAJumpNearTheEnd() async throws {
        try skipOnCI("no sound device")
        let player = RealPlayer(movie: makeItem(id: "m", type: "Movie"))
        defer { player.close() }
        var ends = 0
        player.view.onFinished = { ends += 1 }
        player.play(try await video(channels: 2, seconds: Self.length))
        await waitUntil { (Double(player.view.mpvProperty("time-pos")) ?? 0) > 0.3 }
        // The moments that matter last a few milliseconds: each jump tries another one.
        for jump in 0..<50 {
            player.view.replay(from: Double(Self.length) - 0.16 + Double(jump % 7) * 0.02)
            let moment = Date().addingTimeInterval(Double(jump % 25) * 0.004)
            while Date() < moment { await Task.yield() }
            NotificationCenter.default.post(name: SoundDevice.changed, object: nil)
            try await Task.sleep(nanoseconds: 20_000_000)
            await waitUntil(3) { player.view.mpvProperty("eof-reached") == "yes" }
            guard player.view.mpvProperty("eof-reached") == "yes" else { return XCTFail("stays before the end, jump \(jump)") }
        }
        XCTAssertGreaterThan(ends, 0)
        // Not forgotten: done once the video plays.
        let changes = player.view.soundChanges
        player.view.replay(from: 0)
        await waitUntil { player.view.soundChanges >= changes + 2 && !player.view.mpvProperty("current-ao").isEmpty }
        XCTAssertGreaterThanOrEqual(player.view.soundChanges, changes + 2)
    }

    /// The sound of some files stops before the picture. Opened again after that, it kept the video from reaching its end.
    func testAnotherDeviceOnceTheSoundIsOver() async throws {
        try skipOnCI("no sound device")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jn-short-\(UUID().uuidString).mp4")
        try await TestVideo.make(seconds: 4, sound: true, channels: 2, soundSeconds: 1).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let player = RealPlayer(movie: makeItem(id: "m", type: "Movie"))
        defer { player.close() }
        var ends = 0
        player.view.onFinished = { ends += 1 }
        player.play(file)
        await waitUntil { (Double(player.view.mpvProperty("time-pos")) ?? 0) > 1.5 }
        NotificationCenter.default.post(name: SoundDevice.changed, object: nil)
        await waitUntil { ends == 1 }
        XCTAssertEqual(ends, 1)
    }

    /// Paused after a jump, mpv has not started the sound again: the change waits, and is not forgotten.
    func testAnotherDeviceWhilePausedAfterAJump() async throws {
        try skipOnCI("no sound device")
        let player = RealPlayer(movie: makeItem(id: "m", type: "Movie"))
        defer { player.close() }
        player.play(try await video(channels: 2, seconds: 20))
        await waitUntil { (Double(player.view.mpvProperty("time-pos")) ?? 0) > 0.3 }
        player.view.pause()
        player.view.seek(absolute: 5)
        try await Task.sleep(nanoseconds: 400_000_000)
        let changes = player.view.soundChanges
        NotificationCenter.default.post(name: SoundDevice.changed, object: nil)
        try await Task.sleep(nanoseconds: 300_000_000)
        player.view.play()
        await waitUntil { player.view.soundChanges >= changes + 2 && (Double(player.view.mpvProperty("time-pos")) ?? 0) > 6 }
        XCTAssertGreaterThanOrEqual(player.view.soundChanges, changes + 2)
        XCTAssertGreaterThan(Double(player.view.mpvProperty("time-pos")) ?? 0, 6, "it goes on")
    }

    /// mpv has another listener on the list of devices, for the amplifiers: it still hears.
    func testOnlyTheFaultyListenerIsStopped() async throws {
        typealias Function = @convention(c) (
            AudioObjectID, UnsafePointer<AudioObjectPropertyAddress>, AudioObjectPropertyListenerProc, UnsafeMutableRawPointer?
        ) -> OSStatus
        /// The function that mpv really calls: the one of the app, found before the one of macOS.
        func function(_ name: String) throws -> Function {
            let symbol = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), name))
            var info = Dl_info()
            XCTAssertNotEqual(dladdr(symbol, &info), 0)
            XCTAssertTrue(String(cString: info.dli_fname).contains("Playfin"), String(cString: info.dli_fname))
            return unsafeBitCast(symbol, to: Function.self)
        }
        let (add, remove) = (try function("AudioObjectAddPropertyListener"), try function("AudioObjectRemovePropertyListener"))
        let system = AudioObjectID(kAudioObjectSystemObject)
        func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        }
        var (devices, output) = (address(kAudioHardwarePropertyDevices), address(kAudioHardwarePropertyDefaultOutputDevice))
        let faulty: AudioObjectPropertyListenerProc = { _, _, _, _ in faultyCalls.withLock { $0 += 1 }; return noErr }
        let other: AudioObjectPropertyListenerProc = { _, _, _, _ in otherCalls.withLock { $0 += 1 }; return noErr }

        faultyCalls.withLock { $0 = 0 }
        otherCalls.withLock { $0 = 0 }
        // Two players that start together: both asked before either is known. Then a third one, already known.
        var players: [UInt8] = [1, 2, 3]
        try players.withUnsafeMutableBytes { bytes in
            let start = try XCTUnwrap(bytes.baseAddress)
            XCTAssertEqual(add(system, &devices, other, nil), noErr)
            XCTAssertEqual(add(system, &devices, faulty, start), noErr)
            XCTAssertEqual(add(system, &devices, faulty, start + 1), noErr)
            XCTAssertEqual(add(system, &output, faulty, start), noErr)
            XCTAssertEqual(add(system, &output, faulty, start + 1), noErr)
            XCTAssertEqual(add(system, &devices, faulty, start + 2), noErr)
        }
        try await aDeviceComesAndGoes()
        XCTAssertEqual(faultyCalls.withLock { $0 }, 0)
        XCTAssertGreaterThanOrEqual(otherCalls.withLock { $0 }, 1)

        // Taken back: it no longer hears.
        XCTAssertEqual(remove(system, &devices, other, nil), noErr)
        try await Task.sleep(nanoseconds: 200_000_000)
        let heard = otherCalls.withLock { $0 }
        try await aDeviceComesAndGoes()
        XCTAssertEqual(otherCalls.withLock { $0 }, heard)
    }

    /// The sound goes to the new device without moving the video, nor starting it again when it is paused.
    func testTheSoundIsOpenedAgainForAnotherDevice() async throws {
        try skipOnCI("no sound device")
        let player = RealPlayer(movie: makeItem(id: "m", type: "Movie"))
        defer { player.close() }
        player.play(try await video(channels: 2, seconds: 20))
        await waitUntil { !player.view.mpvProperty("current-ao").isEmpty && (Double(player.view.mpvProperty("time-pos")) ?? 0) > 0.5 }

        func openAgain() async -> Bool {
            // mpv tells both. Asking it all the time whether the sound is closed can miss it: that is very short.
            let changes = player.view.soundChanges
            NotificationCenter.default.post(name: SoundDevice.changed, object: nil)
            func isDone() -> Bool { player.view.soundChanges >= changes + 2 && !player.view.mpvProperty("current-ao").isEmpty }
            await waitUntil { isDone() }
            return isDone()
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
        SoundDevice.outputMayHaveChanged(to: 999_001)
        XCTAssertEqual(told.withLock { $0 }, 2, "the only device came back: nothing plays in it any more")
        SoundDevice.outputMayHaveChanged(to: now)
    }
}
