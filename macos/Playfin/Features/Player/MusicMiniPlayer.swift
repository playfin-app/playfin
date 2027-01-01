import AppKit
import SwiftUI

/// Persistent invisible audio engine host for inline music playback (`model.musicPlayback`).
/// Staying mounted at the root of `ContentView` guarantees zero audio interruption when expanding
/// from `MusicMiniBar` into `ExpandedMusicPlayerView` or collapsing back to browsing.
struct MusicEngineHost: View {
    @Environment(AppModel.self) private var model
    @State private var nowPlaying = NowPlayingCenter()
    @State private var volumeSaveTask: Task<Void, Never>?

    var body: some View {
        if let playback = model.musicPlayback {
            let controller = model.musicController
            ZStack {
                MPVPlayerView(
                    playback: playback,
                    subtitles: [],
                    controller: controller,
                    onStart: { model.reportStart(playback, seconds: $0) },
                    onProgress: { model.reportProgress(playback, seconds: $0, isPaused: $1) },
                    onStop: { [client = model.client] in model.reportStopped(playback, seconds: $0, to: client) },
                    onClose: { model.stopMusic() },
                    onFailure: { model.offlineAlertMessage = $0 },
                    onFinished: { model.musicPlaybackFinished() }
                )
                .frame(width: 1, height: 1)
                .opacity(0)
                .allowsHitTesting(false)

                NowPlayingSync(controller: controller, center: nowPlaying)
                SleepTimerSync(controller: controller, timer: model.sleepTimer, itemId: playback.fileKey, isBook: playback.movie.isAudioBook)
            }
            .onAppear {
                controller.volume = Double(model.settings.values.playerVolume)
                controller.skipBackSeconds = model.settings.values.skipBackSeconds
                controller.skipForwardSeconds = model.settings.values.skipForwardSeconds
                syncTrackCallbacks(controller)
                nowPlaying.start(controller: controller)
                nowPlaying.setItem(playback.movie, artworkURL: model.imageURL(playback.movie, .primary, height: 600))
            }
            .onChange(of: playback.movie.id) { _, _ in
                controller.resetForNewItem()
                syncTrackCallbacks(controller)
                nowPlaying.setItem(playback.movie, artworkURL: model.imageURL(playback.movie, .primary, height: 600))
            }
            .onChange(of: model.nextMusicTrack?.id) { _, _ in syncTrackCallbacks(controller) }
            .onChange(of: model.previousMusicTrack?.id) { _, _ in syncTrackCallbacks(controller) }
            .onChange(of: controller.chapters) { _, chapters in
                if playback.movie.isAudioBook, !chapters.isEmpty {
                    model.cacheChapters(from: chapters, duration: controller.duration, for: playback.movie.id)
                }
                syncTrackCallbacks(controller)
            }
            .onChange(of: model.settings.values.sameVolume) { _, _ in
                controller.engine?.setVolumeGain(model.volumeGain(of: playback.movie))
            }
            .onChange(of: controller.volume) { _, value in
                volumeSaveTask?.cancel()
                volumeSaveTask = Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    guard !Task.isCancelled else { return }
                    model.settings.values.playerVolume = UInt32(max(0, min(100, value)))
                }
            }
            .onDisappear {
                volumeSaveTask?.cancel()
                nowPlaying.stop()
                // The window was closed, and the player with it: the menu bar must not show a music that has stopped.
                if model.musicPlayback != nil { model.stopMusic() }
            }
        }
    }

    private func syncTrackCallbacks(_ controller: PlayerController) {
        if model.musicPlayback?.movie.isAudioBook == true, controller.chapters.count > 1 {
            controller.playNextEpisode = { controller.nextChapter() }
            controller.playPreviousEpisode = { controller.previousChapter() }
        } else {
            controller.playNextEpisode = model.nextMusicTrack != nil ? { model.playNextMusicTrack() } : nil
            controller.playPreviousEpisode = model.previousMusicTrack != nil ? { model.playPreviousMusicTrack() } : nil
        }
    }
}

/// Floating Liquid Glass music bar docked at the bottom of the main window while listening to music.
/// Lets the user keep browsing artists/libraries with Play/Pause, Prev/Next, scrubbing, volume, Queue,
/// and one-click Expand into the full music player view.
struct MusicMiniBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var showQueuePopover = false
    @State private var showChaptersPopover = false
    @State private var showBookmarksPopover = false
    @State private var showOptionsPopover = false
    @State private var isTrackHovered = false

    private var isLight: Bool { colorScheme == .light }

    /// Extra bottom scroll clearance reserved on scrollable pages while the mini-bar is docked,
    /// so the last row (artwork + titles) always scrolls completely clear of the floating bar.
    static let scrollBottomClearance: CGFloat = 104

    var body: some View {
        if let playback = model.musicPlayback {
            let controller = model.musicController
            let song = playback.movie

            VStack(spacing: 8) {
                // Sleek interactive progress scrubber along the top of the mini bar.
                MiniBarScrubber(controller: controller)

                ZStack {
                    HStack(spacing: 14) {
                        trackInfoButton(song: song, controller: controller)
                        Spacer(minLength: 16)
                        rightControls(song: song, controller: controller)
                    }

                    centerTransport(song: song, controller: controller)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .background(miniBarGlass)
            .frame(maxWidth: 860)
            .padding(.horizontal, 28)
            .padding(.bottom, 18)
        }
    }

    private func trackInfoButton(song: Movie, controller: PlayerController) -> some View {
        Button {
            isTrackHovered = false // the big player covers it: the pointer never leaves it
            withAnimation(Theme.Motion.page) { model.isMusicPlayerExpanded = true }
        } label: {
            HStack(spacing: 12) {
                MiniBarCover(song: song, isHovered: isTrackHovered)

                VStack(alignment: .leading, spacing: 2) {
                    Text(song.displayTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                    Text(trackSubtitle(for: song, controller: controller))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: 230, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isTrackHovered = $0 }
        .animation(Theme.Motion.hover, value: isTrackHovered)
        .help(song.isAudioBook ? "Open full audiobook player" : "Open full music player")
    }

    private func trackSubtitle(for song: Movie, controller: PlayerController) -> String {
        let elapsed = formatPlayerTime(controller.displayedTime)
        let total = formatPlayerTime(controller.duration)
        if song.isAudioBook, controller.chapters.count > 1,
           let idx = controller.currentChapterIndex, idx < controller.chapters.count {
            return "\(controller.chapters[idx].title) · \(elapsed) / \(total)"
        }
        if model.musicQueue.count > 1,
           let idx = model.musicQueue.firstIndex(where: { $0.id == song.id }) {
            let place = song.isAudioBook
                ? tr("Part \(idx + 1) of \(model.musicQueue.count)") : tr("Track \(idx + 1) of \(model.musicQueue.count)")
            return "\(place) · \(elapsed) / \(total)"
        }
        return "\(elapsed) / \(total)"
    }

    @ViewBuilder
    private func centerTransport(song: Movie, controller: PlayerController) -> some View {
        let hasChapters = song.isAudioBook && controller.chapters.count > 1
        let isSingleAudiobook = song.isAudioBook && model.musicQueue.count <= 1

        HStack(spacing: hasChapters ? 12 : 16) {
            if hasChapters {
                miniTransportIcon("backward.end.fill", enabled: controller.hasPreviousChapter, help: tr("Previous chapter")) {
                    controller.previousChapter()
                }
                skipButton(controller, forward: false)
            } else if isSingleAudiobook {
                skipButton(controller, forward: false)
            } else {
                miniTransportIcon(
                    "backward.end.fill",
                    enabled: model.previousMusicTrack != nil,
                    help: song.isAudioBook ? tr("Previous part") : tr("Previous track")
                ) {
                    model.playPreviousMusicTrack()
                }
            }

            Button {
                controller.togglePlayPause()
            } label: {
                Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.Colors.accentForeground)
                    .offset(x: controller.isPaused ? 1 : 0)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Theme.Colors.accent))
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(PressableButtonStyle())
            .help(controller.isPaused ? "Play" : "Pause")
            .accessibilityLabel(controller.isPaused ? "Play" : "Pause")

            if hasChapters {
                skipButton(controller, forward: true)
                miniTransportIcon("forward.end.fill", enabled: controller.hasNextChapter, help: tr("Next chapter")) {
                    controller.nextChapter()
                }
            } else if isSingleAudiobook {
                skipButton(controller, forward: true)
            } else {
                miniTransportIcon(
                    "forward.end.fill",
                    enabled: model.nextMusicTrack != nil,
                    help: song.isAudioBook ? tr("Next part") : tr("Next track")
                ) {
                    model.playNextMusicTrack()
                }
            }
        }
    }

    /// The jump chosen in the settings, as in the big player.
    private func skipButton(_ controller: PlayerController, forward: Bool) -> some View {
        let seconds = forward ? controller.skipForwardSeconds : controller.skipBackSeconds
        return miniTransportIcon(
            AppSettings.skipIcon(forward: forward, seconds: seconds), enabled: true,
            help: forward ? tr("Skip forward \(seconds) seconds") : tr("Skip back \(seconds) seconds")
        ) {
            if forward { controller.skipForward() } else { controller.skipBack() }
        }
    }

    private func miniTransportIcon(_ systemImage: String, enabled: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .help(help)
        .accessibilityLabel(help)
    }

    private func rightControls(song: Movie, controller: PlayerController) -> some View {
        @Bindable var bindableController = controller
        let showsChapters = song.isAudioBook && controller.chapters.count > 1
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    controller.toggleMute()
                } label: {
                    let icon = (controller.isMuted || controller.volume == 0)
                        ? "speaker.slash.fill"
                        : (controller.volume < 50 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                    Image(systemName: icon)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(width: 18)
                }
                .buttonStyle(.plain)
                .help("Mute or unmute")

                MiniVolumeSlider(value: $bindableController.volume)
                    .frame(width: 68)
            }
            .padding(.trailing, 4)

            if showsChapters {
                miniIconButton("list.bullet", isActive: showChaptersPopover, help: tr("Chapters")) {
                    showChaptersPopover.toggle()
                }
                .popover(isPresented: $showChaptersPopover, arrowEdge: .top) {
                    ChaptersPopover(controller: controller, close: { showChaptersPopover = false })
                        .environment(\.colorScheme, .dark)
                }
            } else if model.musicQueue.count > 1 || song.isMusicTrack {
                miniIconButton("music.note.list", isActive: showQueuePopover, help: tr("Queue")) {
                    showQueuePopover.toggle()
                }
                .popover(isPresented: $showQueuePopover, arrowEdge: .top) {
                    QueuePopover(
                        items: model.musicQueue.isEmpty ? [song] : model.musicQueue,
                        currentItemId: song.id,
                        onSelect: { item in
                            model.playMusicQueueItem(item)
                            showQueuePopover = false
                        }
                    )
                    .environment(\.colorScheme, .dark)
                }
            }

            if song.isMusicTrack {
                miniIconButton("slider.horizontal.3", isActive: showOptionsPopover, help: tr("Music options")) {
                    showOptionsPopover.toggle()
                }
                .popover(isPresented: $showOptionsPopover, arrowEdge: .top) {
                    MusicOptions(song: song).environment(\.colorScheme, .dark)
                }
            }

            if song.isAudioBook {
                miniIconButton("bookmark", isActive: showBookmarksPopover, help: tr("Bookmarks")) {
                    showBookmarksPopover.toggle()
                }
                .popover(isPresented: $showBookmarksPopover, arrowEdge: .top) {
                    BookmarksPopover(close: { showBookmarksPopover = false })
                        .environment(\.colorScheme, .dark)
                }
            }

            miniIconButton("xmark", help: tr("Stop playback")) {
                withAnimation(Theme.Motion.standard) { model.stopMusic() }
            }
        }
    }

    private func miniIconButton(_ systemImage: String, isActive: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isActive ? Theme.Colors.accentForeground : Theme.Colors.textSecondary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(isActive ? Theme.Colors.accent : Theme.Colors.surface))
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    private var miniBarGlass: some View {
        let topFill = isLight ? Color.white.opacity(0.84) : Color.white.opacity(0.10)
        let bottomFill = isLight ? Color.white.opacity(0.68) : Color.black.opacity(0.38)
        let topBorder = isLight ? Color.black.opacity(0.12) : Color.white.opacity(0.28)
        let bottomBorder = isLight ? Color.black.opacity(0.08) : Color.white.opacity(0.10)

        return RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(isLight ? .regularMaterial : .ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(LinearGradient(colors: [topFill, bottomFill], startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [topBorder, bottomBorder], startPoint: .top, endPoint: .bottom), lineWidth: 0.9)
            )
            .shadow(color: .black.opacity(isLight ? 0.16 : 0.48), radius: 22, y: 8)
    }
}

/// Interactive slim scrubber bar for `MusicMiniBar`.
struct MiniBarScrubber: View {
    @Bindable var controller: PlayerController
    @State private var isHovered = false
    @State private var dragFraction: Double?

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fraction = dragFraction ?? controller.displayedFraction
            let active = isHovered || dragFraction != nil

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Theme.Colors.textTertiary.opacity(0.35))
                    .frame(height: active ? 4 : 3)
                Capsule()
                    .fill(Theme.Colors.accent)
                    .frame(width: width * fraction, height: active ? 4 : 3)
                if active {
                    Circle()
                        .fill(Theme.Colors.accent)
                        .frame(width: 10, height: 10)
                        .offset(x: min(max(width * fraction - 5, 0), width - 10))
                        .transaction { $0.animation = nil }
                }
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard controller.duration > 0 else { return }
                        let f = min(max(value.location.x / width, 0), 1)
                        dragFraction = f
                        controller.isScrubbing = true
                        controller.scrubTime = f * controller.duration
                    }
                    .onEnded { value in
                        defer {
                            dragFraction = nil
                            controller.isScrubbing = false
                        }
                        guard controller.duration > 0 else { return }
                        let f = min(max(value.location.x / width, 0), 1)
                        controller.seek(absolute: f * controller.duration)
                    }
            )
        }
        .frame(height: 12)
        .positionAccessibility(controller)
    }
}

/// Adaptive compact volume slider matching `MusicMiniBar` in both Dark and Light modes.
private struct MiniVolumeSlider: View {
    @Binding var value: Double
    @State private var isHovered = false

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fraction = min(max(value / 100, 0), 1)

            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Colors.textTertiary.opacity(0.35)).frame(height: 3)
                Capsule().fill(Theme.Colors.textPrimary).frame(width: width * fraction, height: 3)
                Circle()
                    .fill(Theme.Colors.textPrimary)
                    .frame(width: isHovered ? 10 : 8, height: isHovered ? 10 : 8)
                    .offset(x: min(max(width * fraction - (isHovered ? 5 : 4), 0), width - (isHovered ? 10 : 8)))
                    .transaction { $0.animation = nil }
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let f = min(max(drag.location.x / width, 0), 1)
                        value = f * 100
                    }
            )
        }
        .frame(height: 18)
        .volumeAccessibility($value)
    }
}

/// Full-window Cinema Pure audio player view expanded from `MusicMiniBar` (music and audiobooks).
/// Shares `model.musicController` so audio continues with zero gap; clicking `<`, the mini-bar button,
/// or pressing Escape collapses smoothly back to the floating mini bar while audio keeps playing.
struct ExpandedMusicPlayerView: View {
    @Environment(AppModel.self) private var model
    let playback: Playback

    @State private var isOverlayHovered = false
    @State private var barHeight: CGFloat = 0
    @State private var isPopoverOpen = false
    /// Controls (header and bottom bar) shown: they fade out after a few seconds without moving the mouse,
    /// like in the video player.
    @State private var isControlsVisible = true
    @State private var autoHideTask: Task<Void, Never>?
    @State private var mouse: CGPoint?
    /// Main window: its close / minimise / zoom buttons are hidden while the player is open, as over the video.
    @State private var hostWindow: NSWindow?
    @FocusState private var isFocused: Bool

    var body: some View {
        let controller = model.musicController
        let song = playback.movie

        ZStack {
            // IMPORTANT: keep the ambient BlurHash inside an `.overlay` + `.clipped()` on `Color.black`,
            // never directly as a `.scaledToFill()` child of the `ZStack`, so square images never inflate
            // the ZStack taller than the window and push the header / bottom controls off-screen.
            Color.black
                .overlay {
                    if let hash = model.blurHash(for: song),
                       let blur = renderBlurHash(blurHash: hash, width: 32, height: 32) {
                        Image(nsImage: blur)
                            .resizable()
                            .scaledToFill()
                            .opacity(0.28)
                    }
                }
                .clipped()
                .ignoresSafeArea()
                .allowsHitTesting(false)

            // Large album / audiobook cover & title, in the centre or next to the lyrics.
            HStack(spacing: 56) {
                cover(of: song, controller: controller)
                if showsLyrics {
                    LyricsView(song: song, controller: controller)
                        .frame(maxWidth: 560)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 56)
            .padding(.bottom, showsLyrics ? 0 : 120)
            .animation(Theme.Motion.page, value: showsLyrics)

            PlayerControlsOverlay(
                movie: song,
                controller: controller,
                isVisible: isControlsVisible,
                onClose: {
                    withAnimation(Theme.Motion.page) { model.isMusicPlayerExpanded = false }
                },
                onToggleFullScreen: {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                },
                onToggleMiniPlayer: {
                    withAnimation(Theme.Motion.page) { model.isMusicPlayerExpanded = false }
                },
                episodeNavigation: expandedNavigation(for: song, controller: controller),
                playbackQueue: (song.isAudioBook && controller.chapters.count > 1) ? [] : model.musicQueue,
                onSelectQueueItem: { model.playMusicQueueItem($0) },
                // No window buttons to avoid (hidden below): the header sits as in the video player.
                headerLeadingInset: 0,
                isOverlayHovered: $isOverlayHovered,
                barHeight: $barHeight,
                isPopoverOpen: $isPopoverOpen
            )

            if controller.showInfoSheet {
                PlayerInfoSheet(movie: song, controller: controller)
                    .transition(Theme.Motion.panelTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Edge to edge like the video player: inside the title bar's safe area, the top gradient started
        // ~30 pt too low and left a lighter band across the window.
        .ignoresSafeArea()
        .background(HostWindowReader { window in
            guard hostWindow !== window else { return }
            hostWindow = window
            PlayerWindowController.hideWindowButtons(of: window)
        })
        .animation(Theme.Motion.panel, value: controller.showInfoSheet)
        .environment(\.colorScheme, .dark)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear {
            isFocused = true
            revealControls()
        }
        .onDisappear {
            autoHideTask?.cancel()
            NSCursor.unhide()
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                hostWindow?.standardWindowButton(button)?.isHidden = false
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                if StillWatching.hasMoved(from: mouse, to: point) { controller.cancelFade() }
                mouse = point
                revealControls()
            case .ended:
                mouse = nil
                scheduleAutoHide()
            }
        }
        // Paused: the controls stay. Playing again: they fade out after the usual delay.
        .onChange(of: controller.isPaused) { _, _ in revealControls() }
        .onKeyPress(.space) {
            controller.togglePlayPause()
            revealControls()
            return .handled
        }
        .onKeyPress("b") {
            guard song.isAudioBook else { return .ignored }
            model.addBookmark()
            revealControls()
            return .handled
        }
        .onKeyPress(.escape) {
            controller.cancelFade()
            if controller.showInfoSheet {
                controller.showInfoSheet = false
            } else {
                withAnimation(Theme.Motion.page) { model.isMusicPlayerExpanded = false }
            }
            return .handled
        }
    }

    private var showsLyrics: Bool { model.showsLyrics && playback.movie.isMusicTrack }

    private func cover(of song: Movie, controller: PlayerController) -> some View {
        VStack(spacing: 20) {
            AsyncArtwork(
                url: model.imageURL(song, .primary, height: 700),
                blurHash: model.blurHash(for: song),
                targetBlurHashSize: CGSize(width: 32, height: 32),
                contentMode: .fill
            ) {
                Color.white.opacity(0.08).overlay(
                    Image(systemName: song.isAudioBook ? "headphones" : "music.note")
                        .font(.system(size: 80))
                        .foregroundStyle(.white.opacity(0.4))
                )
            }
            .frame(width: 320, height: 320)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.55), radius: 28, y: 12)

            VStack(spacing: 6) {
                Text(song.displayTitle)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if let subtitle = expandedSubtitle(for: song, controller: controller) {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: 480)
        }
        .allowsHitTesting(false)
    }

    private func revealControls() {
        NSCursor.unhide()
        withAnimation(Theme.Motion.controls) { isControlsVisible = true }
        scheduleAutoHide()
    }

    /// Same rule as the video player (`ControlsVisibility`): never while paused, hovered or a menu is open.
    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = Task {
            try? await Task.sleep(for: Theme.Motion.controlsHideDelay)
            guard !Task.isCancelled else { return }
            let controller = model.musicController
            if ControlsVisibility.canHide(
                isPaused: controller.isPaused, infoSheetOpen: controller.showInfoSheet,
                overlayHovered: isOverlayHovered, scrubbing: controller.isScrubbing, menuOpen: isPopoverOpen
            ) {
                withAnimation(Theme.Motion.controls) { isControlsVisible = false }
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
    }

    private func expandedSubtitle(for song: Movie, controller: PlayerController) -> String? {
        if song.isAudioBook, controller.chapters.count > 1,
           let idx = controller.currentChapterIndex, idx < controller.chapters.count {
            return controller.chapters[idx].title
        }
        if model.musicQueue.count > 1,
           let idx = model.musicQueue.firstIndex(where: { $0.id == song.id }) {
            return song.isAudioBook
                ? tr("Part \(idx + 1) of \(model.musicQueue.count)") : tr("Track \(idx + 1) of \(model.musicQueue.count)")
        }
        return nil
    }

    private func expandedNavigation(for song: Movie, controller: PlayerController) -> EpisodeNavigation? {
        if song.isAudioBook, controller.chapters.count > 1 {
            return EpisodeNavigation(
                hasPrevious: controller.hasPreviousChapter,
                hasNext: controller.hasNextChapter,
                previousHelp: tr("Previous chapter"),
                nextHelp: tr("Next chapter"),
                onPrevious: { controller.previousChapter() },
                onNext: { controller.nextChapter() }
            )
        }
        if song.isMusicTrack || model.musicQueue.count > 1 {
            return EpisodeNavigation(
                hasPrevious: model.previousMusicTrack != nil,
                hasNext: model.nextMusicTrack != nil,
                previousHelp: song.isAudioBook ? tr("Previous part") : tr("Previous track"),
                nextHelp: song.isAudioBook ? tr("Next part") : tr("Next track"),
                onPrevious: { model.playPreviousMusicTrack() },
                onNext: { model.playNextMusicTrack() }
            )
        }
        return nil
    }
}

/// Cover of the song in the mini bar. Under the pointer, it says what a click does: opens the big player.
struct MiniBarCover: View {
    @Environment(AppModel.self) private var model
    let song: Movie
    let isHovered: Bool

    var body: some View {
        AsyncArtwork(
            url: model.imageURL(song, .primary, height: 160),
            blurHash: model.blurHash(for: song),
            targetBlurHashSize: CGSize(width: 24, height: 24),
            contentMode: .fill
        ) {
            Theme.Colors.surfaceHover.overlay(
                Image(systemName: song.isAudioBook ? "headphones" : "music.note")
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.Colors.textTertiary)
            )
        }
        .overlay {
            if isHovered {
                Color.black.opacity(0.55)
                    .overlay(
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                    )
                    .transition(.opacity)
            }
        }
        .frame(width: 42, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.Colors.hairline, lineWidth: 0.7))
    }
}

/// Reserves bottom scroll clearance inside vertical page `ScrollView`s while the floating `MusicMiniBar`
/// is visible, so cards still glide underneath the translucent bar while scrolling, yet the last row
/// (including artwork and titles) always scrolls completely clear of it.
struct MusicMiniBarBottomSpacer: View {
    @Environment(\.musicMiniBarInset) private var inset

    var body: some View {
        if inset > 0 {
            Color.clear
                .frame(height: inset)
                .allowsHitTesting(false)
        }
    }
}

private struct MusicMiniBarBottomClearanceModifier: ViewModifier {
    @Environment(\.musicMiniBarInset) private var inset

    func body(content: Content) -> some View {
        content.padding(.bottom, inset)
    }
}

extension View {
    /// Adds dynamic bottom clearance while `MusicMiniBar` is docked so the bottom of the page
    /// can always be scrolled completely above the floating mini-bar.
    func musicMiniBarBottomClearance() -> some View {
        modifier(MusicMiniBarBottomClearanceModifier())
    }
}
