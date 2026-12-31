// mpv 0.41 asks macOS to be told when the sound devices change. When its first way of playing fails (a mono track, for
// example), it takes another one and frees the first, which macOS goes on calling: the app closed as soon as headphones
// came or went (mpv issue 18274, fixed in mpv 0.42).
//
// mpv is linked into the app, so its calls arrive here before CoreAudio. Those of that output stop here: SoundDevice.swift
// watches in its place. The others go on unchanged, above all those of the output that sends Dolby and DTS to an amplifier:
// it also watches the list of devices, and takes its request back properly.

#include <CoreAudio/CoreAudio.h>
#include <dlfcn.h>
#include <stdatomic.h>
#include <stdbool.h>

typedef OSStatus (*ListenerFunction)(AudioObjectID, const AudioObjectPropertyAddress *, AudioObjectPropertyListenerProc, void *);

/// Known by what it asks for: it is the only one that also watches the default device.
static _Atomic(AudioObjectPropertyListenerProc) stopped;

static bool isAbout(AudioObjectPropertySelector selector, AudioObjectID object, const AudioObjectPropertyAddress *address) {
    return object == kAudioObjectSystemObject && address && address->mSelector == selector;
}

static bool isStopped(AudioObjectID object, const AudioObjectPropertyAddress *address, AudioObjectPropertyListenerProc listener) {
    return isAbout(kAudioHardwarePropertyDefaultOutputDevice, object, address)
        || (isAbout(kAudioHardwarePropertyDevices, object, address) && listener == atomic_load(&stopped));
}

static OSStatus callCoreAudio(const char *name, AudioObjectID object, const AudioObjectPropertyAddress *address,
                              AudioObjectPropertyListenerProc listener, void *context) {
    ListenerFunction function = (ListenerFunction)dlsym(RTLD_NEXT, name);
    return function ? function(object, address, listener, context) : kAudioHardwareUnspecifiedError;
}

OSStatus AudioObjectAddPropertyListener(AudioObjectID object, const AudioObjectPropertyAddress *address,
                                        AudioObjectPropertyListenerProc listener, void *context) {
    if (isAbout(kAudioHardwarePropertyDefaultOutputDevice, object, address)) {
        // Its request about the list of devices came just before this one, and was passed on if it was not known yet. Two
        // players may start together: taken back each time. When there is nothing to take back, CoreAudio does nothing.
        atomic_store(&stopped, listener);
        AudioObjectPropertyAddress devices = *address;
        devices.mSelector = kAudioHardwarePropertyDevices;
        callCoreAudio("AudioObjectRemovePropertyListener", object, &devices, listener, context);
    }
    if (isStopped(object, address, listener)) return noErr;
    return callCoreAudio("AudioObjectAddPropertyListener", object, address, listener, context);
}

OSStatus AudioObjectRemovePropertyListener(AudioObjectID object, const AudioObjectPropertyAddress *address,
                                           AudioObjectPropertyListenerProc listener, void *context) {
    if (isStopped(object, address, listener)) return noErr;
    return callCoreAudio("AudioObjectRemovePropertyListener", object, address, listener, context);
}
