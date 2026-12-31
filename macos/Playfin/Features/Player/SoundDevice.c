// mpv 0.41 asks macOS to be told when the sound devices change. When its first way of playing fails (a mono track, for
// example), it takes another one and frees the first, which macOS goes on calling: the app closed as soon as headphones
// came or went (mpv issue 18274, fixed in mpv 0.42).
//
// mpv is linked into the app, so its calls arrive here before CoreAudio. Those about the list of devices stop here:
// SoundDevice.swift watches in its place. The others go on unchanged.

#include <CoreAudio/CoreAudio.h>
#include <dlfcn.h>
#include <stdbool.h>

typedef OSStatus (*ListenerFunction)(AudioObjectID, const AudioObjectPropertyAddress *, AudioObjectPropertyListenerProc, void *);

static bool isAboutDevices(AudioObjectID object, const AudioObjectPropertyAddress *address) {
    return object == kAudioObjectSystemObject && address
        && (address->mSelector == kAudioHardwarePropertyDevices || address->mSelector == kAudioHardwarePropertyDefaultOutputDevice);
}

OSStatus AudioObjectAddPropertyListener(AudioObjectID object, const AudioObjectPropertyAddress *address,
                                        AudioObjectPropertyListenerProc listener, void *context) {
    if (isAboutDevices(object, address)) return noErr;
    ListenerFunction real = (ListenerFunction)dlsym(RTLD_NEXT, "AudioObjectAddPropertyListener");
    return real ? real(object, address, listener, context) : kAudioHardwareUnspecifiedError;
}

OSStatus AudioObjectRemovePropertyListener(AudioObjectID object, const AudioObjectPropertyAddress *address,
                                           AudioObjectPropertyListenerProc listener, void *context) {
    if (isAboutDevices(object, address)) return noErr;
    ListenerFunction real = (ListenerFunction)dlsym(RTLD_NEXT, "AudioObjectRemovePropertyListener");
    return real ? real(object, address, listener, context) : kAudioHardwareUnspecifiedError;
}
