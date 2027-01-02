import AppKit
import Libmpv
import OpenGL.GL3
import SwiftUI

/// SwiftUI view that embeds libmpv and stays in sync with PlayerController.
struct MPVPlayerView: NSViewRepresentable {
    let playback: Playback
    var subtitles: [ExternalSubtitle] = []
    var controller: PlayerController
    var onStart: (Double) -> Void
    var onProgress: (Double, Bool) -> Void
    var onStop: (Double) -> Void
    var onClose: () -> Void
    var onFailure: (String) -> Void = { _ in }
    var onFinished: () -> Void = {}
    /// The video cannot be played as it is. True: another stream is on its way, the player waits for it.
    var onUnplayable: ((PlaybackProblem, Double) -> Bool)?

    func makeNSView(context: Context) -> MPVNSView {
        let view = MPVNSView()
        view.controller = controller
        controller.engine = view
        assignCallbacks(to: view)
        view.play(playback)
        if !subtitles.isEmpty {
            view.addSubtitles(subtitles)
        }
        return view
    }

    func updateNSView(_ nsView: MPVNSView, context: Context) {
        nsView.controller = controller
        controller.engine = nsView
        if nsView.currentURL != playback.url {
            // Another item (next episode): the same player loads the new file, without recreating a view.
            // The previous item's stop report goes out with the old callbacks, before they are replaced.
            nsView.finishCurrentItem()
            assignCallbacks(to: nsView)
            nsView.play(playback)
        } else {
            assignCallbacks(to: nsView)
        }
        if !subtitles.isEmpty {
            nsView.addSubtitles(subtitles)
        }
    }

    private func assignCallbacks(to view: MPVNSView) {
        view.onStart = onStart
        view.onProgress = onProgress
        view.onStop = onStop
        view.onClose = onClose
        view.onFailure = onFailure
        view.onFinished = onFinished
        view.onUnplayable = onUnplayable
    }

    static func dismantleNSView(_ nsView: MPVNSView, coordinator: ()) {
        nsView.destroy()
    }
}

/// AppKit view hosting the libmpv OpenGL render layer.
final class MPVNSView: NSView {
    private let mpv: OpaquePointer
    private let mpvLayer: MPVLayer
    private var subtitles: [ExternalSubtitle] = []
    private var addedSubtitles = Set<String>()
    /// One of `subtitles`, to be shown as soon as the file is open.
    private var subtitleToShow: String?
    private var isFileLoaded = false
    /// Asked for while the file was still opening (a chapter, a bookmark).
    private var placeToReach: Double?
    /// The server was told that this item is being played: only then does a stop report make sense.
    private var isBeingReported = false
    /// mpv numbers the files in the order they are asked for: the last one asked for, and the last one it began to open.
    /// Events of the file before can still arrive after `play`: they must not count for the new one.
    private var askedFile: Int64 = 0
    private var openedFile: Int64 = 0
    private var serverProgressTimer: Timer?
    private var playbackSyncTimer: Timer?
    private var isDestroyed = false
    private var lastKnownPosition: Double = 0
    /// The video stays invisible (black behind) until its first frame, then fades in.
    private var isVideoShown = false
    /// Settings read at the start: "auto" or "off" (see `HDROutput`), and smooth motion (needs the display rate).
    private var hdrMode = "auto"
    private var smoothMotion = false
    private var isHDROutput = false
    private var screenObserver: NSObjectProtocol?

    weak var controller: PlayerController?
    var onStart: ((Double) -> Void)?
    var onProgress: ((Double, Bool) -> Void)?
    var onStop: ((Double) -> Void)?
    var onClose: (() -> Void)?
    var onFailure: ((String) -> Void)?
    var onFinished: (() -> Void)?
    var onUnplayable: ((PlaybackProblem, Double) -> Bool)?

    private final class WakeupContext {
        weak var view: MPVNSView?
        init(view: MPVNSView) { self.view = view }
    }
    private var wakeupContext: WakeupContext?

    deinit {
        destroy()
    }

    override init(frame: NSRect) {
        mpv = mpv_create()

        // vo=libmpv: direct drawing in our OpenGL layer
        mpv_set_option_string(mpv, "vo", "libmpv")
        // Disables mpv's primitive OSC and the yellow OSD bar
        mpv_set_option_string(mpv, "osc", "no")
        mpv_set_option_string(mpv, "osd-bar", "no")
        mpv_set_option_string(mpv, "input-default-bindings", "no")
        mpv_set_option_string(mpv, "keep-open", "yes")
        // Hardware decoding, network cache (chosen preset) and languages: see PlayerSettings.swift
        let settings = SettingsStore(dir: AppPaths.supportDirectory.path).load()
        for option in PlayerOptions.current(settings: settings) {
            mpv_set_option_string(mpv, option.name, option.value)
        }
        sound = settings
        hdrMode = settings.hdrMode
        smoothMotion = settings.smoothMotion
        // Fast relative jumps (arrows) on keyframes; precise frame-accurate absolute jump (seek bar),
        // so that playback resumes exactly where the user let go.
        mpv_set_option_string(mpv, "hr-seek", "absolute")
        mpv_set_option_string(mpv, "force-seekable", "yes")
        mpv_initialize(mpv)
        // With keep-open, mpv does not send "end of file": we observe `eof-reached` instead.
        mpv_observe_property(mpv, 0, "eof-reached", MPV_FORMAT_FLAG)
        // Tracks and chapters are only re-read when mpv says they changed (not 4 times per second).
        mpv_observe_property(mpv, 0, "track-list", MPV_FORMAT_NONE)
        mpv_observe_property(mpv, 0, "chapter-list", MPV_FORMAT_NONE)

        mpvLayer = MPVLayer(mpv: mpv, floatingPoint: settings.hdrMode == "auto")
        mpvLayer.opacity = 0
        super.init(frame: frame)
        layer = mpvLayer
        wantsLayer = true

        let ctx = WakeupContext(view: self)
        self.wakeupContext = ctx
        let ctxPtr = Unmanaged.passRetained(ctx).toOpaque()
        mpv_set_wakeup_callback(mpv, { context in
            guard let context else { return }
            let ctx = Unmanaged<WakeupContext>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { [weak ctx] in
                ctx?.view?.readEvents()
            }
        }, ctxPtr)
        SoundDevice.watch()
        NotificationCenter.default.addObserver(self, selector: #selector(openSoundAgain), name: SoundDevice.changed, object: nil)
    }

    /// Headphones came or went: mpv opens the new device, with its own delay between picture and sound.
    /// Not the output that sends Dolby and DTS to an amplifier: it takes the device for itself, macOS then gives another one to
    /// the rest of the Mac, and opening it again would start all over. It watches its device by itself.
    @objc private func openSoundAgain() {
        deviceChanges += 1
        openSoundIfItChanged()
    }

    /// Counted, rather than yes or no: another device can come while the sound is being opened for the former one.
    private var deviceChanges = 0
    private var deviceChangesHeard = 0
    private var isOpeningSound = false

    /// Tried again until the moment is right. It is not:
    /// - at the end of a file: mpv would forget that it is over;
    /// - during a jump, in the last second, or after a sound shorter than the picture: once mpv has read all the sound, it would
    ///   wait for ever, without opening an output nor reaching the end (the next episode would not start).
    private func openSoundIfItChanged() {
        guard deviceChangesHeard < deviceChanges, !isOpeningSound, !isAtEnd else { return }
        isOpeningSound = true
        let (handle, changes) = (handle, deviceChanges)
        Self.pollQueue.async { [weak self] in
            let isDone = handle.withHandle { mpv in
                // Without a duration (a live channel), there is no end to come. Counted at the speed of the playback.
                var (isJumping, left, sound) = (Int32(0), Double.infinity, Double(0))
                mpv_get_property(mpv, "seeking", MPV_FORMAT_FLAG, &isJumping)
                mpv_get_property(mpv, "playtime-remaining", MPV_FORMAT_DOUBLE, &left)
                // No place in the sound: not started yet, or over.
                let isSoundOn = mpv_get_property(mpv, "audio-pts", MPV_FORMAT_DOUBLE, &sound) >= 0
                guard isJumping == 0, left > 1, isSoundOn, let output = mpv_get_property_string(mpv, "current-ao") else { return false }
                defer { mpv_free(output) }
                if String(cString: output) != "coreaudio_exclusive" { mpv_command_string(mpv, "ao-reload") }
                return true
            }
            guard let isDone else { return } // closed
            DispatchQueue.main.asyncAfter(deadline: .now() + (isDone ? 0 : 0.2)) {
                guard let self else { return }
                self.isOpeningSound = false
                if isDone { self.deviceChangesHeard = changes }
                self.openSoundIfItChanged()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// URL of the current item (to know whether another file must be loaded in the same player).
    private(set) var currentURL: String?
    private var currentFileKey: String?

    func play(_ playback: Playback) {
        // Next item in the same player: the old picture fades away, the new one will fade in.
        if isVideoShown { setVideoVisible(false) }
        let isAnotherItem = currentFileKey != nil && currentFileKey != playback.fileKey
        currentFileKey = playback.fileKey
        currentURL = playback.url
        isVideoItem = !playback.movie.isAudio
        playSoundAsItIs(isAnotherItem: isAnotherItem)
        isFileLoaded = false
        placeToReach = nil
        isBeingReported = false
        askedFile += 1
        loadGeneration &+= 1
        // Until mpv gives a position, the item is where it starts (not at 0, nor where the previous item was).
        lastKnownPosition = playback.startSeconds
        cachedPosition = 0
        cachedDuration = 0
        didReportFinished = false
        serverProgressTimer?.invalidate()
        subtitles = playback.subtitles
        subtitleToShow = nil
        addedSubtitles = Set(playback.subtitles.map(\.url))
        // Made for the channels of the previous file: refused with others, it would leave this one silent.
        if !audioFilterInUse.isEmpty { command(["set", "af", ""]) }
        audioFilterInUse = ""
        audioChannels = ""
        expectedAudioId = nil
        // Properties (not options): they replace the previous value instead of adding to it.
        mpv_set_property_string(mpv, "http-header-fields", playback.httpHeader)
        mpv_set_property_string(mpv, "start", playback.startSeconds > 0 ? String(playback.startSeconds) : "none")
        // With a group, everyone starts together: not a single picture before.
        if playback.startsPaused { command(["set", "pause", "yes"]) }
        command(["loadfile", playback.url, "replace"])
        // mpv pauses at the end of a file, and the next one would open paused. After `loadfile`: at its end, the former
        // file would pause again at once. Another quality of the same item stays paused.
        if isAnotherItem, !playback.startsPaused { command(["set", "pause", "no"]) }
        (isReplaying, isAtEnd) = (false, false)
        setVolumeGain(playback.volumeGain)
    }

    /// End of the current item when moving to the next one in the same player: stop report with the position.
    func finishCurrentItem() {
        guard isBeingReported, !isDestroyed else { return }
        onStop?(max(position, lastKnownPosition))
    }

    func addSubtitles(_ newSubtitles: [ExternalSubtitle]) {
        for subtitle in newSubtitles {
            guard !addedSubtitles.contains(subtitle.url) else { continue }
            addedSubtitles.insert(subtitle.url)
            if isFileLoaded {
                command(["sub-add", subtitle.url, "auto", subtitle.title, subtitle.language ?? ""])
                updatePlaybackState()
            } else {
                subtitles.append(subtitle)
            }
        }
    }

    func show(_ subtitle: ExternalSubtitle) {
        // Even an address already seen: the server numbers its files again when there is a new one.
        addedSubtitles.insert(subtitle.url)
        guard isFileLoaded else {
            subtitles.append(subtitle)
            subtitleToShow = subtitle.url
            return
        }
        command(["sub-add", subtitle.url, "select", subtitle.title, subtitle.language ?? ""])
        updatePlaybackState()
    }

    func destroy() {
        guard !isDestroyed else { return }
        isDestroyed = true
        endSleepPrevention()
        serverProgressTimer?.invalidate()
        serverProgressTimer = nil
        playbackSyncTimer?.invalidate()
        playbackSyncTimer = nil
        // Closed before the video started: nothing was played. A stop report would erase the saved position.
        if isBeingReported { onStop?(max(position, lastKnownPosition)) }
        wakeupContext?.view = nil
        mpv_set_wakeup_callback(mpv, nil, nil)
        if let ctx = wakeupContext {
            Unmanaged.passUnretained(ctx).release()
            wakeupContext = nil
        }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        mpvLayer.destroy()
        // Waits for a possible state read in progress on the other thread, forbids the following ones, then stops
        // mpv in the background.
        handle.terminate()
    }

    // MARK: - Screen sleep

    private var sleepActivity: NSObjectProtocol?

    /// Prevents the screen from turning off during playback (mpv does not do it when it draws in our layer). Music only
    /// needs the Mac to stay awake.
    private func beginSleepPrevention() {
        guard sleepActivity == nil else { return }
        sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [isVideoItem ? .idleDisplaySleepDisabled : .idleSystemSleepDisabled, .userInitiated], reason: "Playback in progress"
        )
    }

    private func endSleepPrevention() {
        if let activity = sleepActivity { ProcessInfo.processInfo.endActivity(activity) }
        sleepActivity = nil
    }

    // MARK: - Subtitle Position

    private var lastDispatchedSubPos: Int = 100

    /// Places the subtitles above the control bar (or all the way down), in a single move: mpv
    /// only applies the position at the next video frame, so intermediate steps gave a
    /// jerky "two-step" movement.
    func setSubtitlePosition(_ target: Double) {
        let value = max(50, min(100, Int(target.rounded())))
        guard value != lastDispatchedSubPos, !isDestroyed else { return }
        lastDispatchedSubPos = value
        command(["set", "sub-pos", String(value)])
    }

    var hostWindow: NSWindow? { window }

    // MARK: - Playback controls called by PlayerController

    func seek(relative seconds: Double) {
        command(["seek", String(seconds), "relative+keyframes"])
        updatePlaybackState()
    }

    func seek(absolute seconds: Double) {
        command(["seek", String(seconds), "absolute"])
        updatePlaybackState()
    }

    func togglePause() {
        // Over: "Play" starts again from the beginning, mpv alone would stay at the end.
        if isAtEnd { replay(from: 0); return }
        command(["cycle", "pause"])
        updatePlaybackState()
        reportProgressNow()
    }

    func pause() {
        command(["set", "pause", "yes"])
        updatePlaybackState()
        reportProgressNow()
    }

    func play() {
        command(["set", "pause", "no"])
        updatePlaybackState()
        reportProgressNow()
    }

    var openedURL: String? { currentURL }

    func readPlace() async -> PlayerPlace? {
        guard isFileLoaded, !isDestroyed else { return nil }
        let (handle, generation) = (handle, loadGeneration)
        let place = await withCheckedContinuation { continuation in
            Self.pollQueue.async { continuation.resume(returning: handle.withHandle { PlayerPlace($0) }) }
        }
        return generation == loadGeneration && isFileLoaded ? place : nil
    }

    /// Sends the position to the server right away (pause, end of a jump), on top of the report every 10 s.
    private func reportProgressNow() {
        guard isBeingReported, !isDestroyed else { return }
        // Commands are asynchronous: we let mpv apply the pause / the jump, then read the state again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.isBeingReported, !self.isDestroyed else { return }
            self.onProgress?(max(self.position, self.lastKnownPosition), self.isPaused)
        }
    }

    func replay(from seconds: Double?) {
        guard !isDestroyed else { return }
        if !isFileLoaded { placeToReach = seconds ?? placeToReach }
        guard isFileLoaded, let seconds = seconds ?? (isAtEnd ? 0 : nil) else {
            play()
            return
        }
        command(["seek", String(max(seconds, 0)), "absolute"])
        // At the end, mpv would pause again at once: played once it has left it (see `handlePropertyChange`).
        if isAtEnd { isReplaying = true } else { command(["set", "pause", "no"]) }
        updatePlaybackState()
    }

    /// On top of the volume chosen by the user.
    func setVolumeGain(_ decibels: Double) {
        command(["set", "volume-gain", String(format: "%.2f", decibels)])
    }

    func setVolume(_ volume: Double) {
        guard !isDestroyed else { return }
        command(["set", "volume", String(format: "%.1f", volume)])
    }

    func toggleMute() {
        command(["cycle", "mute"])
        updatePlaybackState()
    }

    func setSpeed(_ speed: Double) {
        command(["set", "speed", String(speed)])
        updatePlaybackState()
    }

    func selectAudio(id: Int) {
        // Another track can have other channels: its own filter comes once they are known.
        if !audioFilterInUse.isEmpty { command(["set", "af", ""]) }
        audioFilterInUse = ""
        audioChannels = ""
        expectedAudioId = id
        command(["set", "aid", String(id)])
        updatePlaybackState()
    }

    func selectSubtitle(id: Int?) {
        command(["set", "sid", id.map(String.init) ?? "no"])
        updatePlaybackState()
    }

    func setRenderingSuspended(_ suspended: Bool) {
        mpvLayer.setRenderingSuspended(suspended)
    }

    func setProperty(_ name: String, to value: String) {
        command(["set", name, value])
    }

    func setAspectRatio(_ ratio: String) {
        command(["set", "video-aspect-override", ratio])
    }

    func setPanScan(_ value: Double) {
        command(["set", "panscan", String(value)])
    }

    func jumpToChapter(_ index: Int) {
        command(["set", "chapter", String(index)])
        updatePlaybackState()
    }

    // MARK: - Sound

    /// Settings of the sound of a video; music is played as it was made.
    private var sound: AppSettings?
    private var isVideoItem = false
    /// "off", "light" or "strong": for this video only.
    private var voices = "off"
    private var audioFilterInUse = ""
    /// Channels of the sound being decoded ("stereo", "5.1(side)"). mpv has none for an instant after each setting.
    private var audioChannels = ""
    /// Track just chosen: until mpv has it, the channels that it gives are those of the former one, whose filter would leave
    /// this one silent.
    private var expectedAudioId: Int?
    /// Counts what mpv has said of the sound as it happened. A state read before that is out of date when it arrives, and
    /// would put the filter of the former track back.
    private(set) var soundChanges = 0

    func setSound(_ settings: AppSettings, voices: String) {
        sound = settings
        self.voices = voices
        guard isVideoItem else { return }
        for option in soundOptions(settings: settings, voices: voices) { command(["set", option.name, option.value]) }
        updateAudioFilter()
    }

    /// The voices chosen for a video do not go to the next one. Music is heard as it was made, whatever was chosen.
    private func playSoundAsItIs(isAnotherItem: Bool) {
        guard var plain = sound else { return }
        let hadVoices = isAnotherItem && voices != "off"
        if hadVoices { voices = "off" }
        if !isVideoItem, plain.nightMode { plain.nightMode = false } else if !hadVoices { return }
        for option in soundOptions(settings: plain, voices: "off") { mpv_set_property_string(mpv, option.name, option.value) }
    }

    private func audioIsKnown(track: Int, channels: String) {
        guard expectedAudioId == nil || expectedAudioId == track else { return }
        expectedAudioId = nil
        updateAudioFilter(channels: channels)
    }

    /// The filter depends on the channels, only known once the sound is decoded. They change with the track, too.
    private func updateAudioFilter(channels: String = "") {
        guard !isDestroyed, let sound, isVideoItem else { return }
        if !channels.isEmpty { audioChannels = channels }
        let filter = audioFilter(settings: sound, voices: voices, channels: audioChannels)
        guard filter != audioFilterInUse else { return }
        audioFilterInUse = filter
        command(["set", "af", filter])
    }

    // MARK: - Picture of the video

    /// The picture is drawn once more, off the screen and at the size of the video. mpv's own `screenshot` commands cannot
    /// read what the video chip has decoded, and this one has the colours seen on screen.
    func captureFrame(withSubtitles: Bool) async -> CapturedFrame? {
        guard isVideoShown, !isDestroyed else { return nil }
        let isHDR = isHDROutput
        let generation = loadGeneration
        var (width, height) = (Int64(0), Int64(0))
        mpv_get_property(mpv, "dwidth", MPV_FORMAT_INT64, &width)
        mpv_get_property(mpv, "dheight", MPV_FORMAT_INT64, &height)
        if !withSubtitles { setSubtitlesHidden(true) }
        defer { if !withSubtitles { setSubtitlesHidden(false) } }
        // Commands are asynchronous: the subtitles leave the picture an instant later.
        if !withSubtitles { try? await Task.sleep(for: .milliseconds(150)) }
        guard !isDestroyed, isVideoShown, generation == loadGeneration else { return nil }
        return await withCheckedContinuation { continuation in
            mpvLayer.capture(width: Int(width), height: Int(height), isHDR: isHDR) { continuation.resume(returning: $0) }
        }
    }

    private func setSubtitlesHidden(_ hidden: Bool) {
        for name in ["sub-visibility", "secondary-sub-visibility"] { command(["set", name, hidden ? "no" : "yes"]) }
    }

    // MARK: - Extracting tracks and chapters

    nonisolated static func readTracks(_ mpv: OpaquePointer) -> [TrackItem] {
        var count: Int64 = 0
        mpv_get_property(mpv, "track-list/count", MPV_FORMAT_INT64, &count)
        var items: [TrackItem] = []

        for i in 0..<count {
            guard let typePtr = mpv_get_property_string(mpv, "track-list/\(i)/type") else { continue }
            let type = String(cString: typePtr)
            mpv_free(typePtr)

            guard type == "audio" || type == "sub" else { continue }

            var id: Int64 = 0
            mpv_get_property(mpv, "track-list/\(i)/id", MPV_FORMAT_INT64, &id)

            var selected: Int32 = 0
            mpv_get_property(mpv, "track-list/\(i)/selected", MPV_FORMAT_FLAG, &selected)

            var title = ""
            if let titlePtr = mpv_get_property_string(mpv, "track-list/\(i)/title") {
                title = String(cString: titlePtr)
                mpv_free(titlePtr)
            }

            var lang: String? = nil
            if let langPtr = mpv_get_property_string(mpv, "track-list/\(i)/lang") {
                lang = String(cString: langPtr)
                mpv_free(langPtr)
            }

            func flag(_ name: String) -> Bool {
                var value: Int32 = 0
                mpv_get_property(mpv, "track-list/\(i)/\(name)", MPV_FORMAT_FLAG, &value)
                return value != 0
            }
            // The second subtitles are "selected" too: only their order tells them from the first ones.
            var order: Int64 = 0
            mpv_get_property(mpv, "track-list/\(i)/main-selection", MPV_FORMAT_INT64, &order)
            let isSecond = selected != 0 && order == 1
            var codec: String?
            if let codecPtr = mpv_get_property_string(mpv, "track-list/\(i)/codec") {
                codec = String(cString: codecPtr)
                mpv_free(codecPtr)
            }
            var channels: Int64 = 0
            let hasChannels = mpv_get_property(mpv, "track-list/\(i)/demux-channel-count", MPV_FORMAT_INT64, &channels) >= 0

            items.append(TrackItem(
                id: Int(id),
                type: type,
                title: title,
                language: lang,
                isSelected: selected != 0 && !isSecond,
                codec: codec,
                channels: hasChannels && channels > 0 ? Int(channels) : nil,
                isForced: flag("forced"),
                isDefault: flag("default"),
                isHearingImpaired: flag("hearing-impaired"),
                isExternal: flag("external"),
                isSecond: isSecond
            ))
        }
        return items
    }

    nonisolated static func readChapters(_ mpv: OpaquePointer) -> [ChapterItem] {
        var count: Int64 = 0
        mpv_get_property(mpv, "chapter-list/count", MPV_FORMAT_INT64, &count)
        var items: [ChapterItem] = []

        for i in 0..<count {
            var time: Double = 0
            mpv_get_property(mpv, "chapter-list/\(i)/time", MPV_FORMAT_DOUBLE, &time)

            var title = tr("Chapter \(i + 1)")
            if let titlePtr = mpv_get_property_string(mpv, "chapter-list/\(i)/title") {
                title = String(cString: titlePtr)
                mpv_free(titlePtr)
            }

            items.append(ChapterItem(index: Int(i), title: title, timeSeconds: time))
        }
        return items
    }

    // MARK: - State synchronisation

    /// Reads the mpv state **off the main thread** then applies it to the interface. While a network stream is
    /// opening, the mpv core is busy: a property read there sometimes waits several seconds, which
    /// blocked the whole interface at the start of playback.
    func updatePlaybackState() {
        guard controller != nil, !isDestroyed, !pollInFlight else { return }
        pollInFlight = true
        let handle = self.handle
        let readLists = listsChanged
        listsChanged = false
        // The position read before the file is loaded is still the previous item's.
        let generation = isFileLoaded ? loadGeneration : nil
        let soundChanges = soundChanges
        Self.pollQueue.async {
            let snapshot = handle.withHandle { MPVSnapshot.read($0, includeLists: readLists) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pollInFlight = false
                guard let snapshot, !self.isDestroyed else { return }
                self.apply(snapshot, isCurrentItem: generation == self.loadGeneration)
                if generation == self.loadGeneration, soundChanges == self.soundChanges {
                    self.audioIsKnown(track: snapshot.audioId, channels: snapshot.audioChannels)
                }
            }
        }
    }

    /// Times the tracks were read again. For the tests.
    private(set) var trackReads = 0

    private func apply(_ snapshot: MPVSnapshot, isCurrentItem: Bool) {
        guard let controller else { return }
        if cachedPaused != snapshot.paused {
            cachedPaused = snapshot.paused
            scheduleSyncTimer()
            // Paused (by someone who fell asleep, too): the screen may turn off.
            if cachedPaused { endSleepPrevention() } else if isFileLoaded { beginSleepPrevention() }
        }
        // The file is still opening: mpv gives a position of 0, or the tracks and chapters of the previous one. Shown, they
        // made a second change of quality start the video again from the beginning.
        guard isCurrentItem else {
            if snapshot.tracks != nil || snapshot.chapters != nil { listsChanged = true } // to be read again
            controller.updateWhileOpening(isPaused: snapshot.paused, isMuted: snapshot.muted, speed: snapshot.speed)
            return
        }
        cachedPosition = snapshot.position
        cachedDuration = snapshot.duration
        if snapshot.position > 0 { lastKnownPosition = snapshot.position }
        // No lists in this snapshot (unchanged): keep the ones already shown.
        let audios = snapshot.tracks?.filter { $0.type == "audio" } ?? controller.audioTracks
        let subs = snapshot.tracks?.filter { $0.type == "sub" } ?? controller.subtitleTracks
        let isFresh = snapshot.tracks != nil
        if isFresh { trackReads += 1 }
        controller.update(
            position: snapshot.position,
            duration: snapshot.duration,
            isPaused: snapshot.paused,
            volume: snapshot.volume,
            isMuted: snapshot.muted,
            speed: snapshot.speed,
            audioTracks: audios,
            subtitleTracks: subs,
            // Lists just read: what they say, nothing included. Otherwise an old answer could never be corrected.
            selectedAudioId: isFresh ? audios.first(where: \.isSelected)?.id : controller.selectedAudioId,
            selectedSubtitleId: isFresh ? subs.first(where: \.isSelected)?.id : controller.selectedSubtitleId,
            selectedSecondSubtitleId: isFresh ? subs.first(where: \.isSecond)?.id : controller.selectedSecondSubtitleId,
            videoCodec: snapshot.videoCodec,
            audioCodec: snapshot.audioCodec,
            audioCodecName: snapshot.audioCodecName,
            audioSampleRate: snapshot.audioSampleRate,
            audioChannelCount: snapshot.audioChannelCount,
            audioChannels: snapshot.audioChannels,
            audioFormat: snapshot.audioFormat,
            audioBitrate: snapshot.audioBitrate,
            audioOutput: snapshot.audioOutput,
            videoResolution: snapshot.resolution,
            cacheDuration: snapshot.cacheDuration,
            hwdecCurrent: snapshot.hwdec
        )
        if let chapters = snapshot.chapters { controller.receiveChapters(chapters) }
    }

    // MARK: - HDR and display

    /// Real HDR or SDR output, and the display rate for smooth motion. Again when the window moves to another
    /// display (an HDR video goes to SDR on a plain monitor, and back).
    private func updateDisplayOutput() {
        guard !isDestroyed else { return }
        let screen = window?.screen ?? NSScreen.main
        let headroom = screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1
        let transfer = stringProperty("video-params/gamma")
        let hdr = mpvLayer.isFloatingPoint && HDROutput.isHDR(mode: hdrMode, transfer: transfer, headroom: headroom)
        if hdr != isHDROutput || hdr {
            for (name, value) in HDROutput.mpvOptions(hdr: hdr, headroom: headroom) {
                command(["set", name, value])
            }
            isHDROutput = hdr
        }
        // With floating-point pixels mpv no longer dithers: SDR got light banding (skies, dark scenes) compared
        // with the 8-bit layer. SDR: dithered to 8 bits as before; HDR: none, the full precision is kept.
        if mpvLayer.isFloatingPoint {
            command(["set", "dither-depth", hdr ? "auto" : "8"])
        }
        // Every video, SDR included: the layer must say how to read its pixels (see `setHDROutput`).
        mpvLayer.setHDROutput(hdr, sdrColorSpace: screen?.colorSpace?.cgColorSpace)
        controller?.dynamicRange = HDROutput.summary(transfer: transfer, hdr: hdr)
        if smoothMotion, let rate = screen?.maximumFramesPerSecond, rate > 0 {
            command(["set", "display-fps-override", String(rate)])
        }
    }

    var keepsScreenOn: Bool { sleepActivity != nil }

    /// Read by the tests.
    func mpvProperty(_ name: String) -> String { stringProperty(name) }

    private func stringProperty(_ name: String) -> String {
        guard let pointer = mpv_get_property_string(mpv, name) else { return "" }
        defer { mpv_free(pointer) }
        return String(cString: pointer)
    }

    // MARK: - Video appearing

    /// Explicit animation: the implicit ones of a view's own layer are turned off by AppKit.
    private func setVideoVisible(_ visible: Bool) {
        isVideoShown = visible
        controller?.isVideoShown = visible
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = mpvLayer.presentation()?.opacity ?? mpvLayer.opacity
        fade.toValue = visible ? 1 : 0
        fade.duration = visible ? Theme.Motion.videoReveal : Theme.Motion.windowFade
        fade.timingFunction = CAMediaTimingFunction(name: visible ? .easeOut : .easeIn)
        mpvLayer.opacity = visible ? 1 : 0
        mpvLayer.add(fade, forKey: "videoFade")
    }

    // MARK: - mpv events

    private func readEvents() {
        guard !isDestroyed else { return }
        while !isDestroyed, let event = mpv_wait_event(mpv, 0)?.pointee,
              event.event_id != MPV_EVENT_NONE {
            switch event.event_id {
            case MPV_EVENT_START_FILE:
                if let data = event.data {
                    openedFile = data.bindMemory(to: mpv_event_start_file.self, capacity: 1).pointee.playlist_entry_id
                }
            case MPV_EVENT_FILE_LOADED where isCurrentFile(openedFile):
                fileLoaded()
            case MPV_EVENT_VIDEO_RECONFIG:
                // Video format known (or changed): HDR or SDR output for this video on this display.
                updateDisplayOutput()
            case MPV_EVENT_AUDIO_RECONFIG where isCurrentFile(openedFile):
                // The track first: if it is the new one, so are its channels.
                let track = Int(stringProperty("aid")) ?? 0
                soundChanges += 1
                audioIsKnown(track: track, channels: stringProperty("audio-params/hr-channels"))
            case MPV_EVENT_PROPERTY_CHANGE:
                handlePropertyChange(event)
            case MPV_EVENT_PLAYBACK_RESTART where isCurrentFile(openedFile):
                // Playback really started (first frame ready, at the resume position): the picture fades in.
                if !isVideoShown {
                    if let problem = missingTrack(), onUnplayable?(problem, lastKnownPosition) == true {
                        abandonFile()
                        break
                    }
                    setVideoVisible(true)
                    beginReports()
                }
                updatePlaybackState()
                reportProgressNow() // end of a jump in the video
            case MPV_EVENT_END_FILE:
                if let data = event.data {
                    let endEvent = data.bindMemory(to: mpv_event_end_file.self, capacity: 1).pointee
                    guard isCurrentFile(endEvent.playlist_entry_id) else { break }
                    if endEvent.reason == MPV_END_FILE_REASON_ERROR {
                        // Never started: the server may have a version that plays. Stopped on the way: a lost connection.
                        if !isVideoShown, onUnplayable?(.cannotOpen, lastKnownPosition) == true {
                            abandonFile()
                            break
                        }
                        onFailure?(tr("This file could not be played: unsupported format or unreachable server."))
                        onClose?()
                    } else if endEvent.reason == MPV_END_FILE_REASON_EOF {
                        onFinished?()
                    }
                }
            default:
                break
            }
        }
    }

    /// Never false for the file asked for last, even if mpv opened more files than it was asked to (a list in a file).
    private func isCurrentFile(_ number: Int64) -> Bool { number >= askedFile }

    /// The file has a picture (or a sound) that mpv could not decode: it then plays the rest without it.
    private func missingTrack() -> PlaybackProblem? {
        guard onUnplayable != nil else { return nil }
        var count: Int64 = 0
        mpv_get_property(mpv, "track-list/count", MPV_FORMAT_INT64, &count)
        var hasVideo = false
        var audioFormats: [String] = []
        // A cover is not a picture to wait for.
        for index in 0..<count where stringProperty("track-list/\(index)/albumart") != "yes" {
            switch stringProperty("track-list/\(index)/type") {
            case "video": hasVideo = true
            case "audio": audioFormats.append(stringProperty("track-list/\(index)/codec"))
            default: break
            }
        }
        if hasVideo, stringProperty("vid") == "no" { return .noPicture }
        // Without a sound output, a file that is perfectly readable has no sound either: only its format counts.
        if !audioFormats.isEmpty, stringProperty("aid") == "no", !decodableFormats().isSuperset(of: audioFormats) { return .noSound }
        return nil
    }

    /// Formats that mpv can decode, as it lists them itself.
    private func decodableFormats() -> Set<String> {
        var count: Int64 = 0
        mpv_get_property(mpv, "decoder-list/count", MPV_FORMAT_INT64, &count)
        return Set((0..<count).map { stringProperty("decoder-list/\($0)/codec") })
    }

    /// This file will not be played: silent while the next one is on its way, and no stop report for it (it would save
    /// the position of a video that was never seen).
    private func abandonFile() {
        isFileLoaded = false
        isBeingReported = false
        serverProgressTimer?.invalidate()
        playbackSyncTimer?.invalidate()
        command(["stop"])
    }

    private var didReportFinished = false
    /// Leaving the end of the item, to play it again.
    private var isReplaying = false
    private var isAtEnd = false

    private func handlePropertyChange(_ event: mpv_event) {
        guard let data = event.data else { return }
        let property = data.bindMemory(to: mpv_event_property.self, capacity: 1).pointee
        let name = String(cString: property.name)
        if name == "track-list" || name == "chapter-list" {
            listsChanged = true
            updatePlaybackState()
            return
        }
        guard name == "eof-reached", isCurrentFile(openedFile), property.format == MPV_FORMAT_FLAG,
              let value = property.data?.bindMemory(to: Int32.self, capacity: 1).pointee else { return }
        isAtEnd = value != 0
        guard value != 0 else { // jumped back: the end can be reported again
            didReportFinished = false
            // Not sooner: still at the end, mpv would pause again at once.
            if isReplaying { command(["set", "pause", "no"]) }
            isReplaying = false
            openSoundIfItChanged()
            return
        }
        let pos = max(position, lastKnownPosition)
        if !didReportFinished, PlaybackEnd.isGenuineEnd(eofReached: true, position: pos, duration: duration) {
            didReportFinished = true
            onFinished?()
        }
    }

    private func fileLoaded() {
        isFileLoaded = true
        didReportFinished = false
        openSoundIfItChanged()
        if let placeToReach {
            command(["seek", String(max(placeToReach, 0)), "absolute"])
            lastKnownPosition = placeToReach
        }
        placeToReach = nil
        if !cachedPaused { beginSleepPrevention() }
        for subtitle in subtitles {
            command(["sub-add", subtitle.url, subtitle.url == subtitleToShow ? "select" : "auto", subtitle.title, subtitle.language ?? ""])
        }
        subtitles = []
        subtitleToShow = nil
        // A video only counts as started with its first picture: a file given up just before (see `missingTrack`) stayed
        // "being watched" on the server.
        if onUnplayable == nil { beginReports() }
        scheduleSyncTimer()
        updatePlaybackState()
    }

    private func beginReports() {
        guard !isBeingReported else { return }
        isBeingReported = true
        onStart?(max(position, lastKnownPosition))
        // Report to the Jellyfin server every 10 s
        serverProgressTimer?.invalidate()
        serverProgressTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isDestroyed else { return }
                let currentPos = max(self.position, self.lastKnownPosition)
                self.onProgress?(currentPos, self.isPaused)
            }
        }
    }

    /// Synchronisation to SwiftUI: 4 times per second during playback, once per second in pause
    /// (nothing moves, but a pause or resume from elsewhere is still seen).
    private func scheduleSyncTimer() {
        guard isFileLoaded else { return }
        playbackSyncTimer?.invalidate()
        playbackSyncTimer = Timer.scheduledTimer(withTimeInterval: isPaused ? 1 : 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isDestroyed else { return }
                self.updatePlaybackState()
            }
        }
    }

    /// Last values read by `updatePlaybackState` (never a blocking read on the main thread).
    private var cachedPosition = 0.0
    private var cachedDuration = 0.0
    private var cachedPaused = false
    private var pollInFlight = false
    /// Changes with each item: a state read for the previous one must not count for the new one.
    private var loadGeneration = 0
    /// Set when mpv reports a change of `track-list` / `chapter-list`: the next read includes them.
    private var listsChanged = true
    private static let pollQueue = DispatchQueue(label: "com.playfin.app.mpv.poll", qos: .userInitiated)
    private lazy var handle = MPVHandle(mpv: mpv)

    private var position: Double { cachedPosition }

    private var duration: Double { cachedDuration }

    private var isPaused: Bool { cachedPaused }

    private func command(_ args: [String]) {
        guard !isDestroyed else { return }
        let cStrings = args.map { strdup($0) }
        var pointers: [UnsafePointer<CChar>?] = cStrings.map { $0.map { UnsafePointer($0) } }
        pointers.append(nil)
        pointers.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            // Asynchronous: the command is queued without waiting for the mpv core (which may be busy
            // opening the stream); the interface never freezes.
            mpv_command_async(mpv, 0, base)
        }
        for ptr in cStrings {
            if let ptr { free(ptr) }
        }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        window?.makeFirstResponder(self)
    }

    // MARK: - Retina screen & Keyboard

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        mpvLayer.contentsScale = window?.backingScaleFactor ?? 2
    }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = window.map { window in
            NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateDisplayOutput() }
            }
        }
        mpvLayer.contentsScale = window?.backingScaleFactor ?? 2
        window?.makeFirstResponder(self)
    }
}

/// OpenGL layer in which mpv draws each frame.
/// Used from the main thread and from its render queue: what they share is under `lock`.
final class MPVLayer: CAOpenGLLayer, @unchecked Sendable {
    private let mpv: OpaquePointer
    private var renderContext: OpaquePointer?
    private let pixelFormat: CGLPixelFormatObj
    private let glContext: CGLContextObj
    private let lock = NSLock()
    private var forceDraw = true
    /// Being closed: nothing is drawn any more.
    private var isDestroyed = false
    /// Window being resized with an animation (picture in picture): mpv no longer draws, Core Animation scales
    /// the last frame instead (smooth; drawing every size in between made the animation jerky).
    private var isRenderingSuspended = false

    /// 16-bit floating-point pixels: values brighter than white, needed by real HDR (EDR).
    let isFloatingPoint: Bool

    init(mpv: OpaquePointer, floatingPoint: Bool = false) {
        self.mpv = mpv
        guard let chosen = Self.choosePixelFormat(floatingPoint: floatingPoint) else {
            fatalError("Could not choose the OpenGL pixel format")
        }
        isFloatingPoint = chosen.isFloatingPoint
        let resolvedPixelFormat = chosen.format
        var glContext: CGLContextObj?
        CGLCreateContext(resolvedPixelFormat, nil, &glContext)
        guard let resolvedContext = glContext else {
            fatalError("Could not create the OpenGL context")
        }
        self.pixelFormat = resolvedPixelFormat
        self.glContext = resolvedContext

        super.init()
        // Rendering driven by mpv, on a dedicated thread (like IINA): when a frame is ready, mpv notifies us and we
        // draw off the main thread. With `isAsynchronous`, Core Animation drew on the main thread at
        // every refresh, which blocked it while playback was starting.
        isAsynchronous = false
        needsDisplayOnBoundsChange = true
        isOpaque = true
        backgroundColor = NSColor.black.cgColor
        // The last frame keeps its proportions while it is scaled during a suspended resize.
        contentsGravity = .resizeAspect
        createRenderContext()
    }

    /// OpenGL pixel format, best first: floating point (HDR) if wanted, then the usual 8-bit one, on the GPU; then
    /// the same with Apple's software renderer, for a Mac without graphics acceleration (a virtual machine, such as
    /// the CI runners), which otherwise could not play at all.
    static func choosePixelFormat(floatingPoint: Bool, allowAccelerated: Bool = true)
        -> (format: CGLPixelFormatObj, isFloatingPoint: Bool)? {
        let base: [CGLPixelFormatAttribute] = [
            kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue),
            kCGLPFADoubleBuffer, kCGLPFAAllowOfflineRenderers,
        ]
        let float: [CGLPixelFormatAttribute] = [kCGLPFAColorFloat, kCGLPFAColorSize, CGLPixelFormatAttribute(64)]
        let software: [CGLPixelFormatAttribute] = [kCGLPFARendererID, CGLPixelFormatAttribute(UInt32(kCGLRendererGenericFloatID))]
        var candidates: [([CGLPixelFormatAttribute], Bool)] = []
        for extra in (allowAccelerated ? [[kCGLPFAAccelerated], software] : [software]) {
            if floatingPoint { candidates.append((base + extra + float, true)) }
            candidates.append((base + extra, false))
        }
        for (attributes, isFloat) in candidates {
            var format: CGLPixelFormatObj?
            var count: GLint = 0
            CGLChoosePixelFormat(attributes + [CGLPixelFormatAttribute(0)], &format, &count)
            if let format { return (format, isFloat) }
        }
        return nil
    }

    override init(layer: Any) {
        guard let other = layer as? MPVLayer else {
            fatalError("MPVLayer expected for the layer initialisation")
        }
        mpv = other.mpv
        isFloatingPoint = other.isFloatingPoint
        pixelFormat = other.pixelFormat
        glContext = other.glContext
        CGLRetainPixelFormat(pixelFormat)
        CGLRetainContext(glContext)
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var bounds: CGRect {
        didSet {
            lock.withLock { forceDraw = true }
            scheduleRender()
        }
    }

    override var contentsScale: CGFloat {
        didSet { lock.withLock { forceDraw = true } }
    }

    /// Real HDR: Extended Dynamic Range in the BT.2100 PQ colour space (what mpv then produces).
    /// SDR: the display's own colour space, which shows mpv's pixels as they are (as with the 8-bit layer). It must
    /// be given with floating-point pixels: without a colour space, macOS reads them as linear light and adds a
    /// gamma curve again, which washed SDR videos out.
    func setHDROutput(_ on: Bool, sdrColorSpace: CGColorSpace?) {
        let space = HDROutput.layerColorSpace(hdr: on, floatingPoint: isFloatingPoint, display: sdrColorSpace)
        guard on != wantsExtendedDynamicRangeContent || space !== colorspace else { return }
        wantsExtendedDynamicRangeContent = on
        colorspace = space
        lock.withLock { forceDraw = true }
        scheduleRender()
    }

    func setRenderingSuspended(_ suspended: Bool) {
        lock.withLock {
            isRenderingSuspended = suspended
            if !suspended { forceDraw = true }
        }
        // Back: a fresh frame at the new size right away.
        if !suspended { scheduleRender() }
    }

    private func createRenderContext() {
        CGLSetCurrentContext(glContext)

        var glInit = mpv_opengl_init_params(
            get_proc_address: { _, name in
                let symbol = CFStringCreateWithCString(nil, name, CFStringBuiltInEncodings.ASCII.rawValue)
                let bundle = CFBundleGetBundleWithIdentifier("com.apple.opengl" as CFString)
                return CFBundleGetFunctionPointerForName(bundle, symbol)
            },
            get_proc_address_ctx: nil)

        "opengl".withCString { apiType in
            withUnsafeMutablePointer(to: &glInit) { glInitPtr in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE,
                                     data: UnsafeMutableRawPointer(mutating: apiType)),
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: glInitPtr),
                    mpv_render_param(),
                ]
                mpv_render_context_create(&renderContext, mpv, &params)
            }
        }
        if let renderContext {
            mpv_render_context_set_update_callback(renderContext, { context in
                guard let context else { return }
                Unmanaged<MPVLayer>.fromOpaque(context).takeUnretainedValue().scheduleRender()
            }, Unmanaged.passUnretained(self).toOpaque())
        }
    }

    private static let renderQueue = DispatchQueue(label: "com.playfin.app.mpv.render", qos: .userInteractive)

    /// A frame is ready (or the size changed): we draw on the render thread.
    func scheduleRender() {
        Self.renderQueue.async { [weak self] in
            guard let self, self.lock.withLock({ !self.isDestroyed && self.renderContext != nil }) else { return }
            self.display()
        }
    }

    override func display() {
        super.display()
        // Off the main thread, the Core Animation transaction must be pushed ourselves.
        if !Thread.isMainThread { CATransaction.flush() }
    }

    deinit {
        destroy()
        CGLReleasePixelFormat(pixelFormat)
        CGLReleaseContext(glContext)
    }

    func destroy() {
        let mustWait = lock.withLock {
            guard !isDestroyed, let renderContext else { return false }
            // No more calls from mpv to this layer nor new pictures, then wait for a render possibly in progress.
            isDestroyed = true
            mpv_render_context_set_update_callback(renderContext, nil, nil)
            return true
        }
        guard mustWait else { return }
        Self.renderQueue.sync {}
        // The context first, then our lock: the order of Core Animation (see `capture`).
        CGLLockContext(glContext)
        lock.withLock {
            guard let renderContext else { return }
            CGLSetCurrentContext(glContext)
            mpv_render_context_free(renderContext)
            self.renderContext = nil
        }
        CGLSetCurrentContext(nil)
        CGLUnlockContext(glContext)
    }

    /// Draws the current picture in memory, at any size.
    func capture(width: Int, height: Int, isHDR: Bool, completion: @escaping @Sendable (CapturedFrame?) -> Void) {
        guard width > 0, height > 0, width <= 16_384, height <= 16_384 else { return completion(nil) }
        Self.renderQueue.async { [self] in
            // Core Animation locks the context, then calls `draw`, which takes our lock: the same order here.
            CGLLockContext(glContext)
            let frame = lock.withLock { drawInMemory(width: width, height: height, isHDR: isHDR) }
            CGLSetCurrentContext(nil)
            CGLUnlockContext(glContext)
            // mpv goes back to the size of the window.
            scheduleRender()
            completion(frame)
        }
    }

    private func drawInMemory(width: Int, height: Int, isHDR: Bool) -> CapturedFrame? {
        guard let renderContext, CGLSetCurrentContext(glContext) == kCGLNoError else { return nil }
        // An error left by someone else is not ours.
        for _ in 0..<16 where glGetError() != GLenum(GL_NO_ERROR) {}
        var (texture, framebuffer) = (GLuint(0), GLuint(0))
        var (previous, alignment): (GLint, GLint) = (0, 4)
        glGetIntegerv(GLenum(GL_PACK_ALIGNMENT), &alignment)
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &previous)
        glGenTextures(1, &texture)
        glGenFramebuffers(1, &framebuffer)
        defer {
            glPixelStorei(GLenum(GL_PACK_ALIGNMENT), alignment)
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(previous))
            glDeleteFramebuffers(1, &framebuffer)
            glDeleteTextures(1, &texture)
            forceDraw = true
        }
        let format = isHDR ? GL_RGBA16F : GL_RGBA8
        glBindTexture(GLenum(GL_TEXTURE_2D), texture)
        glTexImage2D(GLenum(GL_TEXTURE_2D), 0, format, GLsizei(width), GLsizei(height), 0, GLenum(GL_RGBA), GLenum(GL_FLOAT), nil)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), GL_LINEAR)
        glBindTexture(GLenum(GL_TEXTURE_2D), 0)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), texture, 0)
        guard glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER)) == GLenum(GL_FRAMEBUFFER_COMPLETE) else { return nil }

        var fbo = mpv_opengl_fbo(fbo: Int32(framebuffer), w: Int32(width), h: Int32(height), internal_format: format)
        var noWait: CInt = 0
        let drawn = withUnsafeMutablePointer(to: &fbo) { fboPtr in
            withUnsafeMutablePointer(to: &noWait) { waitPtr in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                    // Not flipped: the first line read below is then the top of the picture.
                    mpv_render_param(type: MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, data: waitPtr),
                    mpv_render_param(),
                ]
                return mpv_render_context_render(renderContext, &params)
            }
        }
        guard drawn >= 0 else { return nil }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        let bytesPerRow = width * (isHDR ? 8 : 4)
        var pixels = Data(count: bytesPerRow * height)
        pixels.withUnsafeMutableBytes { buffer in
            glPixelStorei(GLenum(GL_PACK_ALIGNMENT), 1)
            glReadPixels(
                0, 0, GLsizei(width), GLsizei(height), GLenum(isHDR ? GL_RGBA : GL_BGRA),
                GLenum(isHDR ? GL_UNSIGNED_SHORT : GL_UNSIGNED_INT_8_8_8_8_REV), buffer.baseAddress
            )
        }
        guard glGetError() == GLenum(GL_NO_ERROR) else { return nil }
        return CapturedFrame(width: width, height: height, bytesPerRow: bytesPerRow, pixels: pixels, isHDR: isHDR)
    }

    override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj {
        CGLRetainPixelFormat(pixelFormat)
        return pixelFormat
    }

    override func copyCGLContext(forPixelFormat pf: CGLPixelFormatObj) -> CGLContextObj {
        CGLRetainContext(glContext)
        return glContext
    }

    override func canDraw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                          forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) -> Bool {
        lock.withLock {
            guard let renderContext else { return false }
            let newFrame = mpv_render_context_update(renderContext) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0
            return !isRenderingSuspended && (newFrame || forceDraw)
        }
    }

    override func draw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                       forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) {
        lock.withLock {
            guard let renderContext else { return }
            forceDraw = false

            var framebuffer: GLint = 0
            glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &framebuffer)
            var viewport: [GLint] = [0, 0, 0, 0]
            glGetIntegerv(GLenum(GL_VIEWPORT), &viewport)

            // Tells mpv the buffer holds 16-bit floats: no 8-bit dithering, values above white kept for HDR.
            let format: Int32 = isFloatingPoint ? Int32(GL_RGBA16F) : 0
            var fbo = mpv_opengl_fbo(fbo: Int32(framebuffer), w: viewport[2], h: viewport[3], internal_format: format)
            var flipY: CInt = 1
            withUnsafeMutablePointer(to: &fbo) { fboPtr in
                withUnsafeMutablePointer(to: &flipY) { flipPtr in
                    var params = [
                        mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                        mpv_render_param(),
                    ]
                    mpv_render_context_render(renderContext, &params)
                }
            }
            glFlush()
            mpv_render_context_report_swap(renderContext)
        }
    }
}

extension MPVNSView: PlayerEngine {}

/// Access to the mpv player from another thread: a lock prevents reading it while it is being destroyed.
final class MPVHandle: @unchecked Sendable {
    private let mpv: OpaquePointer
    private let lock = NSLock()
    private var valid = true

    init(mpv: OpaquePointer) { self.mpv = mpv }

    func withHandle<T>(_ body: (OpaquePointer) -> T) -> T? {
        lock.lock()
        defer { lock.unlock() }
        return valid ? body(mpv) : nil
    }

    func invalidate() {
        lock.lock()
        valid = false
        lock.unlock()
    }

    /// Stops mpv away from the main thread: closing the network stream and the decoders takes a moment, during
    /// which the interface froze (delay before the library came back). Safe here: the render context is
    /// already freed and nothing else may use the handle any more.
    func terminate() {
        invalidate()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            mpv_terminate_destroy(mpv)
        }
    }
}

/// mpv state read in one go (on a background thread).
struct MPVSnapshot: Sendable {
    var position = 0.0
    var duration = 0.0
    var paused = false
    var volume = 100.0
    var muted = false
    var speed = 1.0
    var cacheDuration = 0.0
    var videoCodec = ""
    var audioCodec = ""
    var audioCodecName = ""
    var audioSampleRate = 0
    var audioChannelCount = 0
    var audioId = 0
    var audioChannels = ""
    var audioFormat = ""
    var audioBitrate = 0.0
    var audioOutput = ""
    var resolution = ""
    var hwdec = ""
    /// `nil` when not read (unchanged since the last read).
    var tracks: [TrackItem]?
    var chapters: [ChapterItem]?

    static func read(_ mpv: OpaquePointer, includeLists: Bool) -> MPVSnapshot {
        var s = MPVSnapshot()
        func double(_ name: String) -> Double {
            var value = 0.0
            mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value)
            return value
        }
        func int64(_ name: String) -> Int {
            var value: Int64 = 0
            mpv_get_property(mpv, name, MPV_FORMAT_INT64, &value)
            return Int(value)
        }
        func flag(_ name: String) -> Bool {
            var value: Int32 = 0
            mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &value)
            return value != 0
        }
        func string(_ name: String) -> String {
            guard let pointer = mpv_get_property_string(mpv, name) else { return "" }
            defer { mpv_free(pointer) }
            return String(cString: pointer)
        }
        s.position = double("time-pos")
        s.duration = double("duration")
        s.paused = flag("pause")
        var volume = 100.0
        mpv_get_property(mpv, "volume", MPV_FORMAT_DOUBLE, &volume)
        s.volume = volume
        s.muted = flag("mute")
        var speed = 1.0
        mpv_get_property(mpv, "speed", MPV_FORMAT_DOUBLE, &speed)
        s.speed = speed
        s.cacheDuration = double("demuxer-cache-duration")
        s.videoCodec = string("video-codec").uppercased()
        s.audioCodec = string("audio-codec").uppercased()
        s.audioCodecName = string("audio-codec-name").uppercased()
        s.audioSampleRate = int64("audio-params/samplerate")
        s.audioChannelCount = int64("audio-params/channel-count")
        s.audioId = int64("aid")
        s.audioChannels = string("audio-params/hr-channels")
        s.audioFormat = string("audio-params/format")
        s.audioBitrate = double("audio-bitrate")
        s.audioOutput = string("current-ao")
        var width: Int64 = 0
        var height: Int64 = 0
        mpv_get_property(mpv, "dwidth", MPV_FORMAT_INT64, &width)
        mpv_get_property(mpv, "dheight", MPV_FORMAT_INT64, &height)
        if width > 0, height > 0 {
            let tier = formatResolutionTier(width: Int(width), height: Int(height))
            s.resolution = tier.map { "\(width) × \(height) (\($0))" } ?? "\(width) × \(height)"
        }
        s.hwdec = string("hwdec-current")
        if includeLists {
            s.tracks = MPVNSView.readTracks(mpv)
            s.chapters = MPVNSView.readChapters(mpv)
        }
        return s
    }
}

extension PlayerPlace {
    init(_ mpv: OpaquePointer) {
        func flag(_ name: String) -> Bool {
            var value: Int32 = 0
            mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &value)
            return value != 0
        }
        var position = 0.0
        mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &position)
        self.init(
            seconds: position, date: Date(), isPaused: flag("pause"), isBusy: flag("seeking") || flag("paused-for-cache"), isAtEnd: flag("eof-reached")
        )
    }
}

/// Headless, audio-less `libmpv` chapter reader for single-file audiobooks (`.m4b`, `.mp3`, `.opus`, `.mka`).
/// Jellyfin does not populate database `Chapters` for `AudioBook` items, whereas `libmpv` reads every
/// embedded chapter format (QuickTime `chap`, Nero `chpl`, ID3v2 `CHAP`, Matroska, Ogg) via lightweight
/// HTTP byte-range header reads without downloading or decoding the audio stream.
enum MPVChapterProbe {
    private static let queue = DispatchQueue(label: "com.playfin.chapter-probe", qos: .utility)

    static func probe(url: String, httpHeader: String, totalDurationSeconds: Double?) async -> [AudiobookChapter] {
        await withCheckedContinuation { continuation in
            queue.async {
                let result = readSync(url: url, httpHeader: httpHeader, totalDurationSeconds: totalDurationSeconds)
                continuation.resume(returning: result)
            }
        }
    }

    private static func readSync(url: String, httpHeader: String, totalDurationSeconds: Double?) -> [AudiobookChapter] {
        guard let mpv = mpv_create() else { return [] }
        defer { mpv_terminate_destroy(mpv) }

        mpv_set_option_string(mpv, "vo", "null")
        mpv_set_option_string(mpv, "ao", "null")
        mpv_set_option_string(mpv, "vid", "no")
        mpv_set_option_string(mpv, "pause", "yes")
        mpv_set_option_string(mpv, "osc", "no")
        mpv_set_option_string(mpv, "osd-bar", "no")
        mpv_set_option_string(mpv, "input-default-bindings", "no")
        mpv_set_option_string(mpv, "ytdl", "no")
        mpv_set_option_string(mpv, "load-scripts", "no")
        mpv_set_option_string(mpv, "config", "no")
        mpv_set_option_string(mpv, "cache", "no")
        mpv_set_option_string(mpv, "demuxer-max-bytes", "2MiB")
        mpv_set_option_string(mpv, "demuxer-readahead-secs", "1")
        mpv_set_option_string(mpv, "network-timeout", "8")
        guard mpv_initialize(mpv) >= 0 else { return [] }

        if !httpHeader.isEmpty {
            mpv_set_property_string(mpv, "http-header-fields", httpHeader)
        }

        let args = ["loadfile", url, "replace"]
        let cStrings = args.map { strdup($0) }
        var pointers: [UnsafePointer<CChar>?] = cStrings.map { $0.map { UnsafePointer($0) } }
        pointers.append(nil)
        pointers.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            mpv_command_async(mpv, 0, base)
        }
        for ptr in cStrings {
            if let ptr { free(ptr) }
        }

        let deadline = Date().addingTimeInterval(8.0)
        while Date() < deadline {
            guard let eventPtr = mpv_wait_event(mpv, 0.2) else { break }
            let eventId = eventPtr.pointee.event_id
            if eventId == MPV_EVENT_FILE_LOADED {
                let raw = MPVNSView.readChapters(mpv)
                var probedDuration: Double = 0
                mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &probedDuration)
                let effectiveDuration = probedDuration > 0 ? probedDuration : totalDurationSeconds
                return AudiobookChapter.fromMPVChapters(raw, totalDurationSeconds: effectiveDuration)
            }
            if eventId == MPV_EVENT_END_FILE || eventId == MPV_EVENT_SHUTDOWN {
                break
            }
        }
        return []
    }
}
