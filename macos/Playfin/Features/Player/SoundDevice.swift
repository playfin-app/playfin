import CoreAudio
import Foundation

/// Tells the players that the sound now goes to another device (headphones, television…).
/// mpv does not watch it itself: see SoundDevice.c.
@MainActor
enum SoundDevice {
    static let changed = Notification.Name("PlayfinSoundDeviceChanged")

    private static var isWatching = false
    private static var current = AudioObjectID(kAudioObjectUnknown)

    /// Once for the whole app: never stopped, so nothing can be called after it is gone.
    static func watch() {
        guard !isWatching else { return }
        isWatching = true
        current = output()
        var address = outputAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            MainActor.assumeIsolated { outputMayHaveChanged(to: output()) }
        }
    }

    /// macOS may say it several times for one change. Without any device, there is nothing to open again.
    static func outputMayHaveChanged(to device: AudioObjectID) {
        guard device != current else { return }
        current = device // even for none: the same one may come back
        guard device != kAudioObjectUnknown else { return }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    private static let outputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    static func output() -> AudioObjectID {
        var (address, device) = (outputAddress, AudioObjectID(kAudioObjectUnknown))
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }
}
