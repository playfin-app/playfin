import Foundation
import SwiftUI
import Observation

/// Represents an audio or subtitle track.
struct TrackItem: Identifiable, Hashable {
    let id: Int
    let type: String // "audio", "sub"
    /// Raw title of the track (may be empty); display goes through `TrackGrouping`.
    var title: String
    var language: String?
    var isSelected: Bool
    var codec: String?
    var channels: Int?
    var isForced = false
    var isDefault = false
    var isHearingImpaired = false
    var isExternal = false
    /// Shown as the second subtitles, at the top of the picture.
    var isSecond = false

    /// Subtitles made of pictures (Blu-ray, DVD) have a fixed place: as second ones, they would cover the first.
    var canBeSecond: Bool { !["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub"].contains(codec ?? "") }
}

/// Represents a chapter of the video.
struct ChapterItem: Identifiable, Hashable {
    let index: Int
    let title: String
    let timeSeconds: Double
    var id: Int { index }
}

/// What the interface asks of the playback engine. The interface never calls libmpv directly:
/// the engine can be replaced or simulated in the tests.
@MainActor
protocol PlayerEngine: AnyObject {
    func togglePause()
    func pause()
    func play()
    /// Position read at once (the one shown can be a quarter of a second old). Nil while nothing is open.
    func readPlace() async -> PlayerPlace?
    /// Address of the item asked for last.
    var openedURL: String? { get }
    func seek(relative seconds: Double)
    func seek(absolute seconds: Double)
    func setVolume(_ volume: Double)
    func toggleMute()
    func setSpeed(_ speed: Double)
    func selectAudio(id: Int)
    func selectSubtitle(id: Int?)
    func setAspectRatio(_ ratio: String)
    func setPanScan(_ value: Double)
    func jumpToChapter(_ index: Int)
    func setSubtitlePosition(_ percent: Double)
    /// Animated window resize: the last frame is scaled instead of drawing every size (smooth animation).
    func setRenderingSuspended(_ suspended: Bool)
    /// Any other mpv property (subtitle style, delay…), applied at once.
    func setProperty(_ name: String, to value: String)
    /// Adds separate subtitles and shows them at once.
    func show(_ subtitle: ExternalSubtitle)
    /// Volume change (dB) on top of the volume chosen.
    func setVolumeGain(_ decibels: Double)
    /// Plays the item from there, even once it is over. Nil: from where it is, or from the beginning once it is over.
    func replay(from seconds: Double?)
    /// Clearer voices and night mode, applied at once.
    func setSound(_ settings: AppSettings, voices: String)
    /// Picture on screen, at the size of the video.
    func captureFrame(withSubtitles: Bool) async -> CapturedFrame?
    /// Window that shows the player (the player keys must only act in this one).
    var hostWindow: NSWindow? { get }
}

extension PlayerEngine {
    func pause() { togglePause() }
    func play() {}
    func readPlace() async -> PlayerPlace? { nil }
    var openedURL: String? { nil }
    func show(_ subtitle: ExternalSubtitle) {}
    func setVolumeGain(_ decibels: Double) {}
    func replay(from seconds: Double?) {
        if let seconds { seek(absolute: seconds) }
        play()
    }
    func setSound(_ settings: AppSettings, voices: String) {}
    func captureFrame(withSubtitles: Bool) async -> CapturedFrame? { nil }
}

/// State controller of the video player, shared between SwiftUI and MPVNSView.
@MainActor
@Observable
final class PlayerController {
    var currentTime: Double = 0
    var duration: Double = 0
    var isPaused: Bool = false
    var isScrubbing: Bool = false
    var scrubTime: Double = 0

    var volume: Double = 100 {
        didSet {
            stopFade()
            engine?.setVolume(volume)
        }
    }
    var isMuted: Bool = false
    var playbackSpeed: Double = 1.0

    var audioTracks: [TrackItem] = []
    var subtitleTracks: [TrackItem] = []
    var chapters: [ChapterItem] = []

    var selectedAudioId: Int? = nil
    var selectedSubtitleId: Int? = nil
    /// Second subtitles, shown at the top of the picture (to learn a language, or for two people).
    var selectedSecondSubtitleId: Int?

    var currentAspectRatio: String = "-1"
    var isZoomed: Bool = false

    var showInfoSheet: Bool = false
    /// Subtitle settings panel (gear of the subtitles window).
    var showSubtitleSettings: Bool = false
    /// Search for subtitles on the web (same window).
    var showSubtitleSearch = false
    /// Kept while the video is open: a download goes on when the window is closed.
    var subtitleSearch = SubtitleSearch()
    /// One of the panels in the centre of the player is open.
    var isPanelOpen: Bool { showInfoSheet || showSubtitleSettings || showSubtitleSearch }
    /// Picture in picture (see `MiniPlayer`): small floating window with compact controls.
    var isMiniPlayer: Bool = false
    /// Frame of the window before the picture in picture, given back on exit.
    @ObservationIgnored var frameBeforeMiniPlayer: NSRect?
    var showCenterSplash: Bool = false
    var centerSplashIcon: String = "play.fill"

    // Live metrics from libmpv
    var videoCodec: String = ""
    var audioCodec: String = ""
    var audioCodecName: String = ""
    var audioSampleRate: Int = 0
    var audioChannelCount: Int = 0
    var audioChannels: String = ""
    /// Voices brought out: "off", "light" or "strong". For this video only.
    var voices = "off"

    /// Films put the voices in the centre channel. In stereo they are mixed with the rest, and nothing brings them out.
    /// True as long as the channels are not known. The track is asked first: a sound sent as it is to an amplifier passes for
    /// stereo.
    var hasVoiceChannel: Bool {
        let channels = audioTracks.first(where: \.isSelected)?.channels ?? audioChannelCount
        // 2.1 and quad have no centre channel, 3.0 has one. From five channels on, there is always one.
        guard (3...4).contains(channels) else { return channels != 1 && channels != 2 }
        let isKnown = !audioChannels.isEmpty && audioChannels != "stereo"
        return !isKnown || Playfin.hasVoiceChannel(channels: audioChannels)
    }
    var audioFormat: String = ""
    var audioBitrate: Double = 0
    var audioOutput: String = ""
    var videoResolution: String = ""
    var cacheDuration: Double = 0
    var hwdecCurrent: String = ""
    /// "SDR", "HDR (PQ), shown in HDR"… (Stream details).
    var dynamicRange: String = ""

    /// False until the first picture of the current file.
    var isVideoShown = false

    /// Sound tracks of the file when the server converts it: the stream itself only has the selected one. Nil in direct
    /// play: mpv's own tracks. Empty if the server could not describe the file.
    var serverAudioTracks: [TrackItem]?
    /// Tracks to offer in place of mpv's own.
    private var offeredAudioTracks: [TrackItem]? { serverAudioTracks.flatMap { $0.isEmpty ? nil : $0 } }
    /// Another of these tracks was chosen: the server must prepare another stream.
    @ObservationIgnored var onSelectServerAudio: ((Int) -> Void)?

    /// Not observed: `MPVPlayerView` assigns it during every view update; a view reading it would then
    /// be redrawn endlessly.
    @ObservationIgnored weak var engine: (any PlayerEngine)?

    /// Preferred languages (settings, then system) to order the track menus.
    var preferredAudioLanguages: [String] = []
    var preferredSubtitleLanguages: [String] = []

    var audioGroups: [LanguageGroup] {
        TrackGrouping.groups(offeredAudioTracks ?? audioTracks, preferred: preferredAudioLanguages)
    }

    var subtitleGroups: [LanguageGroup] {
        TrackGrouping.groups(subtitleTracks, preferred: preferredSubtitleLanguages)
    }

    /// Subtitles that can be shown with the current ones, by language.
    var secondSubtitleGroups: [LanguageGroup] {
        TrackGrouping.groups(subtitleTracks.filter { $0.canBeSecond && $0.id != selectedSubtitleId }, preferred: preferredSubtitleLanguages)
    }

    /// Others are only pictures, with a fixed place: the menu says why they are missing.
    var hasPictureSubtitles: Bool { subtitleTracks.contains { !$0.canBeSecond && $0.id != selectedSubtitleId } }

    var currentAudioTitle: String {
        TrackGrouping.activeSummary(audioGroups) ?? tr("Default track")
    }

    var currentSubtitleTitle: String {
        TrackGrouping.activeSummary(subtitleGroups) ?? tr("Off")
    }

    func update(
        position: Double,
        duration: Double,
        isPaused: Bool,
        volume: Double,
        isMuted: Bool,
        speed: Double,
        audioTracks: [TrackItem],
        subtitleTracks: [TrackItem],
        selectedAudioId: Int?,
        selectedSubtitleId: Int?,
        selectedSecondSubtitleId: Int? = nil,
        videoCodec: String = "",
        audioCodec: String = "",
        audioCodecName: String = "",
        audioSampleRate: Int = 0,
        audioChannelCount: Int = 0,
        audioChannels: String = "",
        audioFormat: String = "",
        audioBitrate: Double = 0,
        audioOutput: String = "",
        videoResolution: String = "",
        cacheDuration: Double = 0,
        hwdecCurrent: String = ""
    ) {
        // Only write what changes: each write to an @Observable property redraws the views that read it,
        // and this function is called 4 times per second.
        if !isScrubbing {
            // After a jump, we keep the target displayed until mpv has reached it: otherwise the slider
            // briefly went back to the old position before moving on (lag effect).
            if let target = pendingSeekTarget {
                if abs(position - target) < 1.5 || Date() > pendingSeekDeadline {
                    pendingSeekTarget = nil
                    if self.currentTime != position { self.currentTime = position }
                }
            } else if self.currentTime != position {
                self.currentTime = position
            }
        }
        if self.duration != duration { self.duration = duration }
        if self.isPaused != isPaused { self.isPaused = isPaused }
        if self.isMuted != isMuted { self.isMuted = isMuted }
        if groupControls == nil, self.playbackSpeed != speed { self.playbackSpeed = speed }
        if self.audioTracks != audioTracks { self.audioTracks = audioTracks }
        let areNewSubtitles = self.subtitleTracks.map(\.id) != subtitleTracks.map(\.id)
        if self.subtitleTracks != subtitleTracks { self.subtitleTracks = subtitleTracks }
        defer {
            applyTrackMemoryIfNeeded()
            applyInitialTrackChoiceIfNeeded()
            applySecondSubtitleIfNeeded()
            if areNewSubtitles { reconsiderSubtitles() }
        }
        if self.selectedAudioId != selectedAudioId { self.selectedAudioId = selectedAudioId }
        let areOthers = self.selectedSubtitleId != selectedSubtitleId || self.selectedSecondSubtitleId != selectedSecondSubtitleId
        if self.selectedSubtitleId != selectedSubtitleId { self.selectedSubtitleId = selectedSubtitleId }
        if self.selectedSecondSubtitleId != selectedSecondSubtitleId { self.selectedSecondSubtitleId = selectedSecondSubtitleId }
        let areFound = areNewSubtitles && !subtitleDelays.isEmpty && subtitleDelays.find(in: subtitleTracks)
        if areFound || (areOthers && !subtitleDelays.isEmpty) { applySubtitleDelays() }
        if !videoCodec.isEmpty, self.videoCodec != videoCodec { self.videoCodec = videoCodec }
        if !audioCodec.isEmpty, self.audioCodec != audioCodec { self.audioCodec = audioCodec }
        if !audioCodecName.isEmpty, self.audioCodecName != audioCodecName { self.audioCodecName = audioCodecName }
        if audioSampleRate > 0, self.audioSampleRate != audioSampleRate { self.audioSampleRate = audioSampleRate }
        if audioChannelCount > 0, self.audioChannelCount != audioChannelCount { self.audioChannelCount = audioChannelCount }
        if !audioChannels.isEmpty, self.audioChannels != audioChannels { self.audioChannels = audioChannels }
        if !audioFormat.isEmpty, self.audioFormat != audioFormat { self.audioFormat = audioFormat }
        if audioBitrate > 0, self.audioBitrate != audioBitrate { self.audioBitrate = audioBitrate }
        if !audioOutput.isEmpty, self.audioOutput != audioOutput { self.audioOutput = audioOutput }
        if !videoResolution.isEmpty, self.videoResolution != videoResolution { self.videoResolution = videoResolution }
        if self.cacheDuration != cacheDuration { self.cacheDuration = cacheDuration }
        if !hwdecCurrent.isEmpty, self.hwdecCurrent != hwdecCurrent { self.hwdecCurrent = hwdecCurrent }
    }

    /// Before the file is loaded, only what does not depend on it.
    func updateWhileOpening(isPaused: Bool, isMuted: Bool, speed: Double) {
        if self.isPaused != isPaused { self.isPaused = isPaused }
        if self.isMuted != isMuted { self.isMuted = isMuted }
        if groupControls == nil, playbackSpeed != speed { playbackSpeed = speed }
    }

    /// Where another stream of the same video must start: the position on screen, or the one this stream was asked for
    /// while it has not shown anything yet.
    func resumePosition(of playback: Playback) -> Double {
        isVideoShown ? currentTime : playback.startSeconds
    }

    /// In a group, what the user asks goes to the others too (see `WatchTogether`).
    var groupControls: GroupControls? {
        didSet { if groupControls != nil, playbackSpeed != 1 { setSpeed(1) } }
    }

    func togglePlayPause() {
        stopFade()
        if let groupControls { groupControls.playPause(); return }
        triggerCenterSplash(icon: isPaused ? "play.fill" : "pause.fill")
        engine?.togglePause()
    }

    /// Second click of a double click: cancels the pause of the first click, without a "Play" icon
    /// (the user only wanted full screen).
    func undoClickPause() {
        splashTask?.cancel()
        showCenterSplash = false
        engine?.togglePause()
    }

    /// Jump lengths (settings), updated when the player opens.
    var skipBackSeconds: UInt32 = 10
    var skipForwardSeconds: UInt32 = 10

    func skipBack() { seek(relative: -Double(skipBackSeconds)) }
    func skipForward() { seek(relative: Double(skipForwardSeconds)) }

    func seek(relative seconds: Double) {
        cancelFade()
        let icon = AppSettings.skipIcon(forward: seconds > 0, seconds: UInt32(abs(seconds)))
        triggerCenterSplash(icon: icon)
        if groupControls != nil { seek(absolute: currentTime + seconds); return }
        engine?.seek(relative: seconds)
    }

    /// Target of a jump in progress (see `update`).
    @ObservationIgnored private var pendingSeekDeadline = Date.distantPast
    private(set) var pendingSeekTarget: Double?

    func seek(absolute seconds: Double) {
        cancelFade()
        let target = duration > 0 ? min(max(seconds, 0), duration) : max(seconds, 0)
        pendingSeekTarget = target
        pendingSeekDeadline = Date().addingTimeInterval(4)
        currentTime = target
        if let groupControls { groupControls.seek(target); return }
        engine?.seek(absolute: target)
    }

    /// The same item asked for again: from there, or (nil) simply playing. Always playing at the end.
    func playAgain(from seconds: Double?) {
        stopFade()
        if let seconds {
            pendingSeekTarget = seconds
            pendingSeekDeadline = Date().addingTimeInterval(4)
            currentTime = seconds
        }
        engine?.replay(from: seconds)
    }

    /// Displayed time: the position during a drag, otherwise the playback position.
    var displayedTime: Double {
        isScrubbing ? scrubTime : currentTime
    }

    /// Fraction played (0…1) for the seek bar.
    var displayedFraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(displayedTime / duration, 0), 1)
    }

    /// Fraction already loaded (playback + read-ahead cache), shown faintly behind the progress.
    var bufferedFraction: Double {
        guard duration > 0 else { return 0 }
        return min(max((currentTime + cacheDuration) / duration, 0), 1)
    }

    func toggleMute() {
        engine?.toggleMute()
    }

    func adjustVolume(by delta: Double) {
        let newVol = min(max(volume + delta, 0), 100)
        volume = newVol
    }

    /// Series of the current episode: the chosen tracks are remembered for it and reapplied to the next episode.
    @ObservationIgnored var trackMemorySeriesId: String?
    @ObservationIgnored fileprivate(set) var appliedTrackMemory = false

    /// Once the tracks are known, applies those chosen for the series during a previous episode.
    private func applyTrackMemoryIfNeeded() {
        guard !appliedTrackMemory, let seriesId = trackMemorySeriesId, !audioTracks.isEmpty || !subtitleTracks.isEmpty
        else { return }
        appliedTrackMemory = true
        guard let preference = TrackMemory.load(seriesId: seriesId) else { return }
        if initialTrackChoice == nil { expectSubtitles(preference) }
        if initialTrackChoice == nil, preference.secondSubtitleLanguage != nil { wantedSecondSubtitle = preference }
        if serverAudioTracks == nil, let audio = TrackMemory.audioChoice(audioTracks, preference: preference), audio != selectedAudioId {
            applyAudio(id: audio)
        }
        if let subtitle = TrackMemory.subtitleChoice(subtitleTracks, preference: preference), subtitle != selectedSubtitleId {
            applySubtitle(id: subtitle)
        }
    }

    /// Tracks chosen on the detail page: they take precedence over those remembered for the series. Each part is
    /// applied only once, as soon as a matching track exists (external subtitles arrive a little later).
    @ObservationIgnored var initialTrackChoice: TrackPreference?

    private func applyInitialTrackChoiceIfNeeded() {
        guard var choice = initialTrackChoice, !audioTracks.isEmpty else { return }
        if choice.subtitleLanguage != nil { expectSubtitles(choice) }
        var applied = false
        if choice.audioLanguage != nil {
            // A converted stream was already asked for with the right one.
            if serverAudioTracks == nil, let audio = TrackMemory.audioChoice(audioTracks, preference: choice), audio != selectedAudioId {
                applyAudio(id: audio)
                applied = true
            }
            choice.audioLanguage = nil
        }
        if choice.subtitlesOff {
            if selectedSubtitleId != nil { applySubtitle(id: nil) }
            choice.subtitlesOff = false
            applied = true
        } else if choice.subtitleLanguage != nil, let subtitle = TrackMemory.subtitleChoice(subtitleTracks, preference: choice) {
            if subtitle != selectedSubtitleId { applySubtitle(id: subtitle) }
            choice.subtitleLanguage = nil
            applied = true
        }
        // Nothing else to apply: we stop looking. Otherwise we try again (subtitles not arrived yet).
        initialTrackChoice = choice.audioLanguage == nil && choice.subtitleLanguage == nil && !choice.subtitlesOff ? nil : choice
        if applied { rememberTracks() }
    }

    /// Subtitles wanted in this stream, and until when a better match than the one found can still replace it.
    @ObservationIgnored private var expectedSubtitles: (preference: TrackPreference, until: Date)?

    private func expectSubtitles(_ preference: TrackPreference) {
        guard expectedSubtitles == nil, preference.subtitleLanguage != nil else { return }
        expectedSubtitles = (preference, Date().addingTimeInterval(20))
    }

    /// The separate files arrive one by one, in any order: the first one of the right language is not always the right one.
    /// What the user chooses meanwhile ends this.
    private func reconsiderSubtitles() {
        guard let (preference, until) = expectedSubtitles else { return }
        guard Date() < until else { expectedSubtitles = nil; return }
        if let choice = TrackMemory.subtitleChoice(subtitleTracks, preference: preference), let first = choice, first != selectedSubtitleId {
            applySubtitle(id: first)
        }
        if let second = TrackMemory.secondSubtitleChoice(subtitleTracks, preference: preference, first: selectedSubtitleId),
           second != selectedSecondSubtitleId {
            applySecondSubtitle(id: second)
        }
    }

    /// Second subtitles to show as soon as they exist: separate files arrive after the video has started.
    @ObservationIgnored private var wantedSecondSubtitle: TrackPreference?

    private func applySecondSubtitleIfNeeded() {
        guard let wanted = wantedSecondSubtitle, selectedSubtitleId != nil,
              let id = TrackMemory.secondSubtitleChoice(subtitleTracks, preference: wanted, first: selectedSubtitleId) else { return }
        wantedSecondSubtitle = nil
        applySecondSubtitle(id: id)
    }

    private func rememberTracks() {
        guard let seriesId = trackMemorySeriesId else { return }
        TrackMemory.save(currentTracks, seriesId: seriesId)
    }

    /// The tracks being used, to find them again in another stream or in the next episode.
    var currentTracks: TrackPreference {
        TrackMemory.preference(
            audio: offeredAudioTracks.map { $0.first(where: \.isSelected) } ?? audioTracks.first { $0.id == selectedAudioId },
            subtitle: subtitleTracks.first { $0.id == selectedSubtitleId },
            second: subtitleTracks.first { $0.id == selectedSecondSubtitleId }
        )
    }

    /// Another stream of the same video (quality, conversion): its tracks have other numbers, everything else stays.
    func prepare(for playback: Playback) {
        let hadDelays = !subtitleDelays.isEmpty
        subtitleDelays.leave(subtitleTracks)
        serverAudioTracks = playback.conversion?.audioTracks
        audioTracks = []
        subtitleTracks = []
        selectedAudioId = nil
        selectedSubtitleId = nil
        selectedSecondSubtitleId = nil
        lastSubtitleId = nil
        lastSecondSubtitleId = nil
        if hadDelays { applySubtitleDelays() }
        expectedSubtitles = nil
        pendingSeekTarget = nil
        // Those read in the file before the conversion are kept, otherwise the server's.
        if let conversion = playback.conversion, chapters.isEmpty { chapters = conversion.chapters }
        // Already in `initialTracks`.
        appliedTrackMemory = playback.conversion != nil
        initialTrackChoice = playback.initialTracks
        wantedSecondSubtitle = playback.initialTracks?.secondSubtitleLanguage == nil ? nil : playback.initialTracks
        videoCodec = ""
        hwdecCurrent = ""
        videoResolution = ""
    }

    /// The user's choice: applied and remembered for the series.
    func selectAudio(id: Int) {
        initialTrackChoice?.audioLanguage = nil
        if let tracks = offeredAudioTracks {
            guard tracks.first(where: \.isSelected)?.id != id else { return }
            serverAudioTracks = tracks.map { track in
                var updated = track
                updated.isSelected = track.id == id
                return updated
            }
            rememberTracks()
            onSelectServerAudio?(id)
            return
        }
        applyAudio(id: id)
        rememberTracks()
    }

    func selectSubtitle(id: Int?) {
        initialTrackChoice?.subtitleLanguage = nil
        initialTrackChoice?.subtitlesOff = false
        expectedSubtitles = nil
        if id == nil { wantedSecondSubtitle = nil }
        applySubtitle(id: id)
        rememberTracks()
    }

    /// Nil: only one. They go away with the first ones.
    func selectSecondSubtitle(id: Int?) {
        wantedSecondSubtitle = nil
        expectedSubtitles = nil
        applySecondSubtitle(id: id)
        rememberTracks()
    }

    private func applyAudio(id: Int) {
        selectedAudioId = id
        audioTracks = audioTracks.map { track in
            var updated = track
            updated.isSelected = track.id == id
            return updated
        }
        engine?.selectAudio(id: id)
    }

    private func applySecondSubtitle(id: Int?) {
        guard id != selectedSecondSubtitleId, id == nil || id != selectedSubtitleId else { return }
        selectedSecondSubtitleId = id
        subtitleTracks = subtitleTracks.map { track in
            var updated = track
            updated.isSecond = track.id == id
            return updated
        }
        engine?.setProperty("secondary-sid", to: id.map(String.init) ?? "no")
        if !subtitleDelays.isEmpty { applySubtitleDelays() }
    }

    private func applySubtitle(id: Int?) {
        // mpv does not show the same ones twice: they leave the top first.
        if id == nil || id == selectedSecondSubtitleId { applySecondSubtitle(id: nil) }
        selectedSubtitleId = id
        subtitleTracks = subtitleTracks.map { track in
            var updated = track
            updated.isSelected = track.id == id
            return updated
        }
        engine?.selectSubtitle(id: id)
        if !subtitleDelays.isEmpty { applySubtitleDelays() }
    }

    func setSpeed(_ speed: Double) {
        playbackSpeed = speed
        engine?.setSpeed(speed)
    }

    /// [ and ] keys: one speed down or up.
    func stepSpeed(faster: Bool) {
        guard groupControls == nil else { return }
        setSpeed(PlaybackSpeeds.step(from: playbackSpeed, faster: faster))
    }

    /// Episodes around the current one, for the N and P keys (nil: none). Not observed: only read on a key press.
    @ObservationIgnored var playNextEpisode: (() -> Void)?
    /// Told of the media keys (see `AppModel.isAnswer`). True: the key was an answer, it does nothing else.
    @ObservationIgnored var isAnswer: ((_ goesOn: Bool) -> Bool)?
    @ObservationIgnored var playPreviousEpisode: (() -> Void)?

    /// Subtitle track turned off by the C key: turned on again by the next press.
    @ObservationIgnored private(set) var lastSubtitleId: Int?
    @ObservationIgnored private var lastSecondSubtitleId: Int?

    /// C key: turns the subtitles off, or back on (the last track used, otherwise the preferred language).
    func toggleSubtitles() {
        if let current = selectedSubtitleId {
            lastSubtitleId = current
            lastSecondSubtitleId = selectedSecondSubtitleId
            selectSubtitle(id: nil)
        } else if let id = SubtitleToggle.trackToTurnOn(lastUsed: lastSubtitleId, groups: subtitleGroups) {
            selectSubtitle(id: id)
            if let second = lastSecondSubtitleId, subtitleTracks.contains(where: { $0.id == second }) { selectSecondSubtitle(id: second) }
        }
    }

    func setAspectRatio(_ ratio: String) {
        currentAspectRatio = ratio
        if isZoomed {
            isZoomed = false
            engine?.setPanScan(0)
        }
        engine?.setAspectRatio(ratio)
    }

    func toggleZoom() {
        isZoomed.toggle()
        engine?.setPanScan(isZoomed ? 1.0 : 0.0)
    }

    /// Position in `chapters` matching the current playback time (`nil` when there are no chapters).
    var currentChapterIndex: Int? {
        guard !chapters.isEmpty else { return nil }
        return chapters.lastIndex { $0.timeSeconds <= displayedTime + 0.5 } ?? 0
    }

    var hasPreviousChapter: Bool {
        guard let idx = currentChapterIndex else { return false }
        return idx > 0
    }

    var hasNextChapter: Bool {
        guard let idx = currentChapterIndex else { return false }
        return idx + 1 < chapters.count
    }

    func previousChapter() {
        guard let idx = currentChapterIndex, idx > 0 else { return }
        jumpToChapter(chapters[idx - 1].index)
    }

    func nextChapter() {
        guard let idx = currentChapterIndex, idx + 1 < chapters.count else { return }
        jumpToChapter(chapters[idx + 1].index)
    }

    /// List read by mpv in the stream. A converted stream has no chapter: those of the file stay.
    func receiveChapters(_ list: [ChapterItem]) {
        guard serverAudioTracks == nil || !list.isEmpty, chapters != list else { return }
        chapters = list
    }

    func jumpToChapter(_ index: Int) {
        cancelFade()
        // mpv does not know the chapters of a converted video: a jump to their time instead. So does a group.
        if serverAudioTracks != nil || groupControls != nil {
            if let chapter = chapters.first(where: { $0.index == index }) { seek(absolute: chapter.timeSeconds) }
            return
        }
        if let chapter = chapters.first(where: { $0.index == index }) {
            pendingSeekTarget = chapter.timeSeconds
            pendingSeekDeadline = Date().addingTimeInterval(4)
            currentTime = chapter.timeSeconds
        }
        engine?.jumpToChapter(index)
    }

    func setSubtitlePosition(_ percent: Double) {
        engine?.setSubtitlePosition(percent)
    }

    /// 0: right at the top.
    func setSecondSubtitlePosition(_ percent: Double) {
        engine?.setProperty("secondary-sub-pos", to: String(Int(percent.rounded())))
    }

    // MARK: Message, picture of the video, sleep timer

    /// Short message at the top of the player.
    private(set) var notice: PlayerNotice?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    func show(_ notice: PlayerNotice) {
        noticeTask?.cancel()
        withAnimation(Theme.Motion.standard) { self.notice = notice }
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(Theme.Motion.standard) { self.notice = nil }
        }
    }

    /// Saves the picture on screen in Pictures ▸ Playfin.
    func capture(title: String, withSubtitles: Bool) {
        // One at a time: the subtitles hidden for one of them would come back in the other.
        guard !isCapturing else { return }
        isCapturing = true
        let seconds = currentTime
        Task {
            defer { isCapturing = false }
            let frame = await engine?.captureFrame(withSubtitles: withSubtitles)
            let file = await Task.detached { () -> URL? in
                guard let image = frame?.image() else { return nil }
                return try? CaptureFile.save(image, name: CaptureFile.name(title: title, seconds: seconds))
            }.value
            show(file == nil
                ? PlayerNotice(text: tr("The picture could not be saved."), systemImage: "exclamationmark.triangle")
                : PlayerNotice(text: tr("Picture saved in Pictures ▸ Playfin"), systemImage: "camera", file: file))
        }
    }

    @ObservationIgnored private var isCapturing = false
    @ObservationIgnored private var fadeTask: Task<Void, Never>?
    @ObservationIgnored private var fadeHasPaused = false

    /// End of the sleep timer: the sound goes down slowly, then the playback is paused. The volume chosen by the user does
    /// not change.
    func fadeOutAndPause(over duration: Double = 10) {
        guard !isPaused, !isFadingOut else { return }
        fadeTask = Task {
            let steps = 40
            for step in 1...steps {
                try? await Task.sleep(for: .seconds(duration / Double(steps)))
                guard !Task.isCancelled else { return }
                engine?.setVolume(volume * (1 - Double(step) / Double(steps)))
            }
            // Not toggled: `isPaused` is a little late, a video just paused would play again.
            engine?.pause()
            fadeHasPaused = true
            // Once paused: the sound would come back for an instant.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            stopFade()
            show(PlayerNotice(text: tr("Paused by the sleep timer"), systemImage: "moon.zzz.fill"))
        }
    }

    /// The sound is going down: nothing else must start by itself.
    var isFadingOut: Bool { fadeTask != nil }

    /// Someone is there after all. Too late once the pause is asked for: it goes to its end.
    func cancelFade() {
        if !fadeHasPaused { stopFade() }
    }

    /// Whatever its state: something else is played, or the user acts on the playback.
    func stopFade() {
        guard let fade = fadeTask else { return }
        fade.cancel()
        fadeTask = nil
        fadeHasPaused = false
        engine?.setVolume(volume)
    }

    /// For subtitles out of sync. This video only.
    private(set) var subtitleDelays = SubtitleDelays()

    func adjustSubtitleDelay(of id: Int, by seconds: Double) {
        setSubtitleDelay(of: id, to: subtitleDelays[id] + seconds)
    }

    func setSubtitleDelay(of id: Int, to seconds: Double) {
        subtitleDelays.set(seconds, for: id)
        applySubtitleDelays()
    }

    /// mpv has one delay for each place, whatever the track shown there: given again when a track changes.
    private func applySubtitleDelays() {
        for (name, id) in [("sub-delay", selectedSubtitleId), ("secondary-sub-delay", selectedSecondSubtitleId)] {
            engine?.setProperty(name, to: String(format: "%.2f", subtitleDelays[id]))
        }
    }

    /// Size, colour and background chosen in the player: applied at once, the same way as at the start.
    func applySubtitleStyle(_ settings: AppSettings) {
        for (name, value) in SubtitleStyle.liveOptions(settings: settings) {
            engine?.setProperty(name, to: value)
        }
    }

    private var splashTask: Task<Void, Never>?
    /// Changes on every action: the centre icon is a new view (clean fade, no blending with the old one).
    private(set) var splashId = 0

    /// New item loaded in the same player (next episode): we clear what concerned the old one.
    func resetForNewItem() {
        currentTime = 0
        duration = 0
        audioTracks = []
        subtitleTracks = []
        chapters = []
        selectedAudioId = nil
        selectedSubtitleId = nil
        selectedSecondSubtitleId = nil
        lastSubtitleId = nil
        lastSecondSubtitleId = nil
        pendingSeekTarget = nil
        appliedTrackMemory = false
        initialTrackChoice = nil
        serverAudioTracks = nil
        videoCodec = ""
        audioCodec = ""
        audioCodecName = ""
        audioSampleRate = 0
        audioChannelCount = 0
        audioChannels = ""
        voices = "off"
        audioFormat = ""
        audioBitrate = 0
        audioOutput = ""
        videoResolution = ""
        dynamicRange = ""
        showInfoSheet = false
        showSubtitleSearch = false
        subtitleSearch = SubtitleSearch()
        wantedSecondSubtitle = nil
        expectedSubtitles = nil
        stopFade()
        // mpv keeps the delays from one file to the next: the next episode starts in sync.
        if !subtitleDelays.isEmpty {
            subtitleDelays = SubtitleDelays()
            applySubtitleDelays()
        }
    }

    /// Centre icon (play, pause, jump): animated appearance; a second quick press starts again from zero
    /// instead of being hidden too early by the first.
    private func triggerCenterSplash(icon: String) {
        splashTask?.cancel()
        withAnimation(Theme.Motion.splashIn) {
            centerSplashIcon = icon
            splashId &+= 1
            showCenterSplash = true
        }
        splashTask = Task {
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            withAnimation(Theme.Motion.splashOut) { showCenterSplash = false }
        }
    }
}
