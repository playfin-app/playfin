import AppKit
import SwiftUI

/// Modern video player with a native macOS / PlxNative interface.
struct NativePlayerView: View {
    let playback: Playback
    let subtitles: [ExternalSubtitle]
    var onStart: (Double) -> Void
    var onProgress: (Double, Bool) -> Void
    var onStop: (Double) -> Void
    var onClose: () -> Void
    var onFailure: (String) -> Void = { _ in }
    var onFinished: () -> Void = {}
    var onUnplayable: ((PlaybackProblem, Double) -> Bool)?
    var skipBackSeconds: UInt32 = 10
    var skipForwardSeconds: UInt32 = 10
    var segments: [MediaSegment] = []
    var trickplay: TrickplayPreview?
    var initialVolume: UInt32 = 100
    var onVolumeChange: (UInt32) -> Void = { _ in }
    /// "Next episode" card (only when the automatic playback is on: it counts down).
    var upNext: Movie?
    var onPlayUpNext: () -> Void = {}
    /// Episodes around the current one (buttons and N / P keys), whatever the automatic playback setting.
    var nextEpisode: Movie?
    var previousEpisode: Movie?
    var onPlayPrevious: () -> Void = {}
    var preferredAudioLanguages: [String] = []
    var preferredSubtitleLanguages: [String] = []

    @Environment(AppModel.self) private var model
    @State private var controller = PlayerController()
    @State private var isControlsVisible = true
    @State private var isOverlayHovered = false
    @State private var autoHideTask: Task<Void, Never>? = nil
    @State private var keyMonitor: Any? = nil
    @State private var barHeight: CGFloat = 0
    @State private var playerHeight: CGFloat = 0
    @State private var upNextDismissed = false
    @State private var isPopoverOpen = false
    /// When a window (tracks, options) last closed, and the filter of the clicks that only close it.
    @State private var popoverClosedAt: Date?
    @State private var menuClickGuard = MenuClickGuard()
    @State private var volumeSaveTask: Task<Void, Never>?
    @State private var nowPlaying = NowPlayingCenter()
    /// Last place of the mouse: a picture that changes under it is not someone who moves it.
    @State private var mouse: CGPoint?

    var body: some View {
        ZStack {
            // 1. OpenGL video rendering (libmpv)
            MPVPlayerView(
                playback: playback,
                subtitles: subtitles,
                controller: controller,
                onStart: onStart,
                onProgress: onProgress,
                onStop: onStop,
                onClose: onClose,
                onFailure: onFailure,
                onFinished: onFinished,
                onUnplayable: onUnplayable
            )

            // 1 bis. The first pictures of a conversion take a few seconds.
            if model.isConverting || (playback.conversion != nil && !controller.isVideoShown) {
                ConversionNotice(isCompact: controller.isMiniPlayer)
            }

            // 2. Click area on the video: pause reacts on the first click (without waiting for a possible double click);
            // a double click silently cancels that pause and goes full screen.
            VideoClickArea(dragsWindow: controller.isMiniPlayer) { click in
                model.userIsWatching()
                // A click beside an open window only closes it: no pause.
                switch menuClickGuard.filter(click, menuOpen: isPopoverOpen, menuClosedAt: popoverClosedAt) {
                case .togglePause:
                    // In a group, a click would stop the film of the others: the button and the space bar do it.
                    if controller.groupControls == nil { controller.togglePlayPause() }
                    revealControls()
                case .undoPauseAndToggleFullScreen:
                    if controller.groupControls == nil { controller.undoClickPause() }
                    toggleFullScreen()
                case .ignore:
                    break
                }
            }

            // 3. Animated indicator in the centre on actions (Play, Pause, Forward/Back 10s)
            // Only one icon at a time: each action creates a new icon (identifier) that replaces the
            // previous one with a fade, with no overlap or scale effect.
            if controller.showCenterSplash {
                Image(systemName: controller.centerSplashIcon)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 84, height: 84)
                    .background(Circle().fill(.black.opacity(0.45)))
                    .id(controller.splashId)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            // 3 bis. "Skip intro / credits" when the server has spotted a segment
            // 3 ter. "Next episode" card during the end credits (or the last 30 seconds)
            // Both read the position in their own view: this one is not redrawn 4 times per second.
            // Not in the small window: no room.
            if !controller.isMiniPlayer {
            SegmentSkipOverlay(controller: controller, segments: segments,
                               isControlsVisible: isControlsVisible, barHeight: barHeight,
                               hasUpNextCard: upNext != nil && !upNextDismissed)
            }
            if let next = upNext, !controller.isMiniPlayer {
                UpNextOverlay(
                    controller: controller, episode: next, segments: segments,
                    isDismissed: upNextDismissed, isControlsVisible: isControlsVisible, barHeight: barHeight,
                    onPlay: onPlayUpNext,
                    onDismiss: { withAnimation(Theme.Motion.standard) { upNextDismissed = true } }
                )
            }

            // 4. Native control interface over the video (compact in picture in picture)
            if controller.isMiniPlayer {
                MiniPlayerControls(controller: controller, isVisible: isControlsVisible,
                                   onClose: onClose, onExit: toggleMiniPlayer)
            } else {
            PlayerControlsOverlay(
                movie: playback.movie,
                controller: controller,
                isVisible: isControlsVisible,
                onClose: onClose,
                onToggleFullScreen: toggleFullScreen,
                onToggleMiniPlayer: toggleMiniPlayer,
                episodeNavigation: episodeNavigation,
                segments: segments,
                trickplay: trickplay,
                quality: playback.isStreamed ? model.streamingQuality : nil,
                onSelectQuality: { quality in
                    model.changeQuality(quality, of: playback, at: controller.resumePosition(of: playback), tracks: controller.currentTracks)
                },
                isOverlayHovered: $isOverlayHovered,
                barHeight: $barHeight,
                isPopoverOpen: $isPopoverOpen
            )
            }

            NowPlayingSync(controller: controller, center: nowPlaying)
            SleepTimerSync(controller: controller, timer: model.sleepTimer, itemId: playback.fileKey, isBook: false)

            if !controller.isMiniPlayer, controller.notice == nil { WaitingForGroupBadge() }

            if let notice = controller.notice, !controller.isMiniPlayer {
                PlayerNoticeView(notice: notice)
                    .padding(.top, 76)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            }
            if model.isAskingStillWatching, let next = nextEpisode {
                StillWatchingCard(next: next, onContinue: { model.continueWatching() }, onStop: onClose)
                    .transition(.opacity)
            }

            // 5. Modal window of the playback information
            if controller.showInfoSheet {
                PlayerInfoSheet(movie: playback.movie, controller: controller, conversion: playback.conversion)
                    .transition(Theme.Motion.panelTransition)
            }
            if controller.showSubtitleSettings {
                SubtitleSettingsSheet(controller: controller, settings: model.settings)
                    .transition(Theme.Motion.panelTransition)
            }
            if controller.showSubtitleSearch {
                SubtitleSearchSheet(
                    target: SubtitleTarget(playback), preferredLanguages: preferredSubtitleLanguages,
                    language: controller.subtitleSearch.language ?? preferredSubtitleLanguages.first ?? "en", search: controller.subtitleSearch,
                    onClose: { controller.showSubtitleSearch = false },
                    onAdded: { added in
                        controller.engine?.show(added)
                        controller.show(PlayerNotice(text: tr("Subtitles added"), systemImage: "captions.bubble"))
                    }
                )
                    .transition(Theme.Motion.panelTransition)
            }
        }
        .background(Color.black)
        // The panels open and close from many places (menu, ✕, Esc, gear): animated here once for all.
        .animation(Theme.Motion.panel, value: controller.showInfoSheet)
        .animation(Theme.Motion.panel, value: controller.showSubtitleSettings)
        .animation(Theme.Motion.panel, value: controller.showSubtitleSearch)
        .animation(Theme.Motion.controls, value: model.isAskingStillWatching)
        .animation(Theme.Motion.controls, value: model.together.isWaiting)
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { playerHeight = geo.size.height }
                .onChange(of: geo.size.height) { _, height in playerHeight = height }
        })
        .onChange(of: isControlsVisible) { _, _ in updateSubtitlePosition() }
        .onChange(of: controller.isMiniPlayer) { _, _ in updateSubtitlePosition() }
        .onChange(of: isPopoverOpen) { _, open in if !open { popoverClosedAt = Date() } }
        // The volume changes continuously during a drag: it is saved once the gesture is over (a file write
        // at every position made the slider jerky).
        .onChange(of: controller.volume) { _, value in
            volumeSaveTask?.cancel()
            volumeSaveTask = Task {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                onVolumeChange(UInt32(max(0, min(100, value))))
            }
        }
        // Next episode (or another version) in the same player: we start again from a clean state.
        .onChange(of: playback.fileKey) { _, _ in
            controller.resetForNewItem()
            controller.trackMemorySeriesId = playback.movie.itemType == "Episode" ? playback.movie.seriesId : nil
            prepareStream()
            upNextDismissed = false
            nowPlaying.setItem(playback.movie, artworkURL: model.imageURL(playback.movie, .primary, height: 600))
            revealControls()
        }
        // Heard at once. The night mode stays for the next videos, not the voices.
        .onChange(of: [controller.voices, String(model.settings.values.nightMode)]) { _, _ in
            controller.engine?.setSound(model.settings.values, voices: controller.voices)
        }
        // Same video, another stream (quality, conversion).
        .onChange(of: playback.url) { _, _ in prepareStream() }
        // Another sound track was refused: the menu goes back to the one that is heard.
        .onChange(of: model.isConverting) { _, isConverting in
            if !isConverting { controller.serverAudioTracks = playback.conversion?.audioTracks }
        }
        // The episodes around arrive a little after the start (server request).
        .onChange(of: nextEpisode?.id, initial: true) { _, _ in
            controller.playNextEpisode = nextEpisode != nil ? onPlayUpNext : nil
        }
        .onChange(of: previousEpisode?.id, initial: true) { _, _ in
            controller.playPreviousEpisode = previousEpisode != nil ? onPlayPrevious : nil
        }
        .onChange(of: barHeight) { _, _ in if isControlsVisible { updateSubtitlePosition() } }
        .onChange(of: playerHeight) { _, _ in if isControlsVisible { updateSubtitlePosition() } }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                if StillWatching.hasMoved(from: mouse, to: point) { model.userIsWatching() }
                mouse = point
                revealControls()
            case .ended:
                scheduleAutoHide()
            }
        }
        // May subtitles be looked for? Asked again once the server is back.
        .task(id: model.isServerUnreachable) { await model.loadListRights() }
        .onAppear { controller.isAnswer = { [weak model] in model?.isAnswer(goesOn: $0) ?? false } }
        .onAppear {
            model.videoController = controller
            controller.volume = Double(initialVolume)
            controller.skipBackSeconds = skipBackSeconds
            controller.skipForwardSeconds = skipForwardSeconds
            controller.preferredAudioLanguages = preferredAudioLanguages
            controller.preferredSubtitleLanguages = preferredSubtitleLanguages
            controller.trackMemorySeriesId = playback.movie.itemType == "Episode" ? playback.movie.seriesId : nil
            prepareStream()
            revealControls()
            setupKeyMonitor()
            nowPlaying.start(controller: controller)
            nowPlaying.setItem(playback.movie, artworkURL: model.imageURL(playback.movie, .primary, height: 600))
        }
        .onDisappear {
            controller.stopFade()
            NSCursor.unhide()
            removeKeyMonitor()
            nowPlaying.stop()
        }
    }

    private func prepareStream() {
        controller.prepare(for: playback)
        controller.onSelectServerAudio = { index in
            model.changeConvertedAudio(to: index, of: playback, at: controller.resumePosition(of: playback), tracks: controller.currentTracks)
        }
    }

    /// Previous / next buttons, for an episode or a video played from a list.
    private var episodeNavigation: EpisodeNavigation? {
        let isInList = model.isPlayingVideoQueue
        guard isInList || playback.movie.itemType == "Episode" else { return nil }
        return EpisodeNavigation(
            hasPrevious: previousEpisode != nil,
            hasNext: nextEpisode != nil,
            previousHelp: isInList ? tr("Previous in the list (P)") : tr("Previous episode (P)"),
            nextHelp: isInList ? tr("Next in the list (N)") : tr("Next episode (N)"),
            onPrevious: onPlayPrevious,
            onNext: onPlayUpNext
        )
    }

    private func updateSubtitlePosition() {
        // The compact controls leave the bottom of the picture free.
        controller.setSubtitlePosition(SubtitleLayout.position(
            barHeight: barHeight, playerHeight: playerHeight, controlsVisible: isControlsVisible && !controller.isMiniPlayer
        ))
        controller.setSecondSubtitlePosition(SubtitleLayout.secondPosition(
            playerHeight: playerHeight, controlsVisible: isControlsVisible && !controller.isMiniPlayer
        ))
    }

    private func revealControls() {
        NSCursor.unhide()
        withAnimation(Theme.Motion.controls) {
            isControlsVisible = true
        }
        scheduleAutoHide()
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = Task {
            try? await Task.sleep(for: Theme.Motion.controlsHideDelay)
            guard !Task.isCancelled else { return }
            // Do not hide the controls if the video is paused, the mouse is on the controls or a popup is open
            if ControlsVisibility.canHide(
                isPaused: controller.isPaused, infoSheetOpen: controller.isPanelOpen,
                overlayHovered: isOverlayHovered, scrubbing: controller.isScrubbing, menuOpen: isPopoverOpen
            ) {
                withAnimation(Theme.Motion.controls) {
                    isControlsVisible = false
                }
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
    }

    /// The player window (its own, see `PlayerWindowController`): its full screen goes away with it.
    private func toggleFullScreen() {
        // From the small window, F or a double click give the big player back.
        if controller.isMiniPlayer { toggleMiniPlayer(); return }
        (controller.engine?.hostWindow ?? NSApplication.shared.keyWindow)?.toggleFullScreen(nil)
    }

    /// Picture in picture on or off (see `MiniPlayer`).
    private func toggleMiniPlayer() {
        guard let window = controller.engine?.hostWindow else { return }
        if controller.isMiniPlayer {
            MiniPlayer.exit(window, to: controller.frameBeforeMiniPlayer, video: controller.engine)
            controller.frameBeforeMiniPlayer = nil
            controller.isMiniPlayer = false
        } else {
            // The panels are as wide as the small window: closed.
            controller.showInfoSheet = false
            controller.showSubtitleSettings = false
            controller.showSubtitleSearch = false
            MiniPlayer.enter(window, video: controller.engine) { previous in
                controller.frameBeforeMiniPlayer = previous
                controller.isMiniPlayer = true
            }
        }
        revealControls()
    }

    private func setupKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let inPlayerWindow = event.window != nil && event.window === controller.engine?.hostWindow
            let typing = event.window?.firstResponder is NSText
            guard PlayerKeyAction.shouldHandle(
                    eventWindowIsPlayerWindow: inPlayerWindow, isTypingText: typing,
                    hasCommandModifier: event.modifierFlags.contains(.command)),
                  let action = PlayerKeyAction.from(
                    keyCode: event.keyCode, withShift: event.modifierFlags.contains(.shift), withOption: event.modifierFlags.contains(.option))
            else { return event }
            if model.isAnswer(goesOn: action == .togglePause || action == .nextEpisode) { return nil }
            switch action {
            case .escape:
                let window = controller.engine?.hostWindow
                switch EscapeAction.resolve(
                    infoSheetOpen: controller.showInfoSheet, subtitleSettingsOpen: controller.showSubtitleSettings || controller.showSubtitleSearch,
                    isFullScreen: window?.styleMask.contains(.fullScreen) == true
                ) {
                case .closeInfoSheet: controller.showInfoSheet = false
                case .closeSubtitleSettings:
                    controller.showSubtitleSettings = false
                    controller.showSubtitleSearch = false
                case .leaveFullScreen: window?.toggleFullScreen(nil)
                case .nothing: break
                }
            case .togglePause: controller.togglePlayPause()
            case .toggleFullScreen: toggleFullScreen()
            case .toggleMute: controller.toggleMute()
            case .skipBack: controller.skipBack()
            case .skipForward: controller.skipForward()
            case .volumeUp: controller.adjustVolume(by: 5)
            case .volumeDown: controller.adjustVolume(by: -5)
            // Read on the controller: this closure is created once, `nextEpisode` here would stay the first value.
            case .nextEpisode:
                guard let play = controller.playNextEpisode else { return event }
                play()
            case .previousEpisode:
                guard let play = controller.playPreviousEpisode else { return event }
                play()
            case .toggleSubtitles: controller.toggleSubtitles()
            case .capture(let withSubtitles):
                guard let movie = model.playback?.movie else { return event }
                controller.capture(title: movie.captureTitle, withSubtitles: withSubtitles)
            case .slower: controller.stepSpeed(faster: false)
            case .faster: controller.stepSpeed(faster: true)
            }
            if action != .escape { revealControls() }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}

/// "Skip intro / credits" button. Reads the playback position itself: the player around it is not
/// redrawn on each position read.
private struct SegmentSkipOverlay: View {
    let controller: PlayerController
    let segments: [MediaSegment]
    let isControlsVisible: Bool
    let barHeight: CGFloat
    /// The "Next episode" card takes the same corner: while it shows, it replaces "Skip credits" (which comes back if
    /// the card is hidden).
    let hasUpNextCard: Bool

    var body: some View {
        if let offer = SegmentSkip.offer(at: controller.currentTime, in: segments),
           !(hasUpNextCard && UpNextRule.isShown(at: controller.currentTime, duration: controller.duration, segments: segments)) {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button {
                        controller.seek(absolute: offer.targetSeconds)
                    } label: {
                        Label(offer.title, systemImage: "forward.end.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(.white))
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 32)
                    // Above the control bar when it is visible
                    .padding(.bottom, isControlsVisible ? barHeight + 12 : 48)
                }
            }
            .transition(.opacity.combined(with: .move(edge: .trailing)))
            .animation(Theme.Motion.standard, value: isControlsVisible)
        }
    }
}

/// "Next episode" card during the end credits (or the last 30 seconds). Reads the position itself.
private struct UpNextOverlay: View {
    let controller: PlayerController
    let episode: Movie
    let segments: [MediaSegment]
    let isDismissed: Bool
    let isControlsVisible: Bool
    let barHeight: CGFloat
    let onPlay: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        if !isDismissed, UpNextRule.isShown(at: controller.currentTime, duration: controller.duration, segments: segments) {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    UpNextCard(
                        episode: episode,
                        secondsLeft: max(0, Int(controller.duration - controller.currentTime)),
                        onPlay: onPlay,
                        onDismiss: onDismiss
                    )
                    .padding(.trailing, 32)
                    .padding(.bottom, isControlsVisible ? barHeight + 12 : 40)
                }
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
            .animation(Theme.Motion.standard, value: isControlsVisible)
        }
    }
}

/// Shown while the server prepares a converted stream.
struct ConversionNotice: View {
    var isCompact = false

    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(isCompact ? .small : .regular)
            if !isCompact {
                Text("The server is converting this video…").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.82))
            }
        }
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

/// Window of technical information about the current playback.
struct PlayerInfoSheet: View {
    let movie: Movie
    let controller: PlayerController
    var conversion: Conversion?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Stream details")
                    .font(.headline)
                    .foregroundStyle(.white)

                Spacer()

                Button {
                    controller.showInfoSheet = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
            }

            Divider()
            VStack(alignment: .leading, spacing: 10) {
                InfoRow(label: tr("Title"), value: movie.displayTitle)
                InfoRow(label: tr("Mode"), value: Conversion.modeText(conversion))
                if movie.isAudio {
                    audioDetailRows
                } else {
                    videoDetailRows
                }
                InfoRow(label: tr("Position"), value: "\(formatPlayerTime(controller.currentTime)) / \(formatPlayerTime(controller.duration))")
                InfoRow(label: tr("Speed"), value: formatPlaybackSpeed(controller.playbackSpeed))
            }
        }
        .padding(22)
        .frame(width: 420)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(.regularMaterial)
                .shadow(radius: 30)
        )
    }

    @ViewBuilder
    private var audioDetailRows: some View {
        if let container = movie.container {
            InfoRow(label: tr("Container"), value: container.uppercased())
        }
        if let codec = Self.cleanAudioCodec(name: controller.audioCodecName, fallback: controller.audioCodec) {
            InfoRow(label: tr("Audio codec"), value: codec)
        }
        if let bitrate = Self.formatBitrate(controller.audioBitrate) {
            InfoRow(label: tr("Bitrate"), value: bitrate)
        }
        if let rate = Self.formatSampleRate(controller.audioSampleRate) {
            InfoRow(label: tr("Sample rate"), value: rate)
        }
        if let channels = Self.formatChannels(layout: controller.audioChannels, count: controller.audioChannelCount) {
            InfoRow(label: tr("Channels"), value: channels)
        }
        if let format = Self.formatSampleFormat(controller.audioFormat) {
            InfoRow(label: tr("Sample format"), value: format)
        }
        if let output = Self.formatAudioOutput(controller.audioOutput) {
            InfoRow(label: tr("Audio output"), value: output)
        }
        if controller.cacheDuration > 0 {
            InfoRow(label: tr("RAM cache"), value: tr("\(String(format: "%.1f", controller.cacheDuration)) s ahead"))
        }
        if !controller.chapters.isEmpty {
            InfoRow(label: tr("Chapters"), value: "\(controller.chapters.count)")
        }
    }

    @ViewBuilder
    private var videoDetailRows: some View {
        if !controller.videoResolution.isEmpty {
            InfoRow(label: tr("Resolution"), value: controller.videoResolution)
        } else if let badge = movie.resolutionBadge {
            InfoRow(label: tr("Resolution"), value: badge)
        }
        if !controller.videoCodec.isEmpty {
            InfoRow(label: tr("Video codec"), value: controller.videoCodec)
        }
        InfoRow(
            label: tr("Decoding"),
            value: (controller.hwdecCurrent.isEmpty || controller.hwdecCurrent == "no")
                ? tr("Software (CPU)")
                : tr("VideoToolbox (Hardware)")
        )
        if !controller.dynamicRange.isEmpty {
            InfoRow(label: tr("Dynamic range"), value: controller.dynamicRange)
        }
        if controller.cacheDuration > 0 {
            InfoRow(label: tr("RAM cache"), value: tr("\(String(format: "%.1f", controller.cacheDuration)) s ahead"))
        }
        if let container = movie.container {
            InfoRow(label: tr("Container"), value: container.uppercased())
        }
        let codec = Self.cleanAudioCodec(name: controller.audioCodecName, fallback: controller.audioCodec)
        InfoRow(
            label: tr("Audio track"),
            value: codec.map { "\(controller.currentAudioTitle) (\($0))" } ?? controller.currentAudioTitle
        )
        InfoRow(label: tr("Subtitles"), value: controller.currentSubtitleTitle)
    }

    /// Turns raw mpv codec strings (`"eac3"`, `"FLAC (FREE LOSSLESS AUDIO CODEC)"`) into clean labels.
    static func cleanAudioCodec(name: String, fallback: String) -> String? {
        let raw = name.isEmpty ? fallback : name
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = trimmed.components(separatedBy: " (").first ?? trimmed
        switch base.uppercased() {
        case "EAC3": return "Dolby Digital+ (E-AC-3)"
        case "AC3": return "Dolby Digital (AC-3)"
        case "TRUEHD": return "Dolby TrueHD"
        case "FLAC": return tr("FLAC (Lossless)")
        case "ALAC": return "ALAC (Apple Lossless)"
        case "AAC": return "AAC"
        case "MP3": return "MP3"
        case "OPUS": return "Opus"
        case "VORBIS": return "Vorbis"
        case "DTS": return "DTS"
        default: return base.uppercased()
        }
    }

    static func formatSampleRate(_ hz: Int) -> String? {
        guard hz > 0 else { return nil }
        if hz % 1000 == 0 { return "\(hz / 1000) kHz" }
        return String(format: "%.1f kHz", Double(hz) / 1000.0)
    }

    static func formatBitrate(_ bitsPerSecond: Double) -> String? {
        guard bitsPerSecond > 0 else { return nil }
        if bitsPerSecond >= 1_000_000 {
            return String(format: "%.2f Mbps", bitsPerSecond / 1_000_000.0)
        }
        return "\(Int((bitsPerSecond / 1000.0).rounded())) kbps"
    }

    static func formatChannels(layout: String, count: Int) -> String? {
        let clean = layout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            let label = switch clean.lowercased() {
            case "mono": tr("Mono")
            case "stereo": tr("Stereo")
            default: clean.prefix(1).uppercased() + clean.dropFirst()
            }
            return count > 0 ? tr("\(label) (\(count) ch)") : label
        }
        guard count > 0 else { return nil }
        switch count {
        case 1: return tr("\(tr("Mono")) (\(1) ch)")
        case 2: return tr("\(tr("Stereo")) (\(2) ch)")
        default: return tr("\(count) channels")
        }
    }

    static func formatSampleFormat(_ raw: String) -> String? {
        switch raw.lowercased() {
        case "u8", "u8p": return "8-bit PCM"
        case "s16", "s16p": return "16-bit PCM"
        case "s24", "s24p": return "24-bit PCM"
        case "s32", "s32p": return "32-bit PCM"
        case "float", "floatp": return "32-bit float"
        case "double", "doublep": return "64-bit float"
        case "": return nil
        default: return raw.uppercased()
        }
    }

    static func formatAudioOutput(_ raw: String) -> String? {
        switch raw.lowercased() {
        case "": return nil
        case "coreaudio": return "macOS CoreAudio"
        case "coreaudio_exclusive": return tr("macOS CoreAudio (Exclusive)")
        default: return raw
        }
    }
}

private struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 100, alignment: .leading)
            Text(value)
                .font(.caption.bold())
                .foregroundStyle(.white)
        }
    }
}

/// Formats seconds as "00:45:12" or "45:12".
func formatPlayerTime(_ seconds: Double) -> String {
    guard !seconds.isNaN, !seconds.isInfinite, seconds >= 0 else { return "00:00" }
    let total = Int(seconds)
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 {
        return String(format: "%d:%02d:%02d", h, m, s)
    } else {
        return String(format: "%02d:%02d", m, s)
    }
}

/// "Next episode" card (Plex style): thumbnail, title, countdown, "Play now".
struct UpNextCard: View {
    @Environment(AppModel.self) private var model
    let episode: Movie
    let secondsLeft: Int
    let onPlay: () -> Void
    let onDismiss: () -> Void

    private var countdown: String {
        if episode.itemType == "Episode" {
            return secondsLeft > 0 ? tr("Next episode in \(secondsLeft) s") : tr("Next episode")
        }
        return secondsLeft > 0 ? tr("Up next in \(secondsLeft) s") : tr("Up next")
    }

    var body: some View {
        HStack(spacing: 14) {
            AsyncArtwork(
                url: model.episodeThumbnailURL(episode, height: 240),
                blurHash: episode.primaryBlurHash,
                targetBlurHashSize: CGSize(width: 32, height: 18),
                contentMode: .fill
            )
            .frame(width: 150, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))

            VStack(alignment: .leading, spacing: 6) {
                Text(countdown)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                Text(episode.episodeSubtitle ?? episode.name)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .frame(maxWidth: 220, alignment: .leading)
                HStack(spacing: 8) {
                    Button(action: onPlay) {
                        Label("Play now", systemImage: "play.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(.white))
                    }
                    .buttonStyle(PressableButtonStyle())
                    Button("Hide", action: onDismiss)
                        .buttonStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .padding(12)
        .background(GlassPanel(cornerRadius: Theme.Radius.panel))
    }
}
