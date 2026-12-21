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
                    onStart: { model.reportStart(playback.movie, seconds: $0) },
                    onProgress: { model.reportProgress(playback.movie, seconds: $0, isPaused: $1) },
                    onStop: { model.reportStopped(playback.movie, seconds: $0) },
                    onClose: { model.stopMusic() },
                    onFailure: { model.offlineAlertMessage = $0 },
                    onFinished: { model.musicPlaybackFinished() }
                )
                .frame(width: 1, height: 1)
                .opacity(0)
                .allowsHitTesting(false)

                NowPlayingSync(controller: controller, center: nowPlaying)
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
            }
        }
    }

    private func syncTrackCallbacks(_ controller: PlayerController) {
        controller.playNextEpisode = model.nextMusicTrack != nil ? { model.playNextMusicTrack() } : nil
        controller.playPreviousEpisode = model.previousMusicTrack != nil ? { model.playPreviousMusicTrack() } : nil
    }
}

/// Floating Liquid Glass music bar docked at the bottom of the main window while listening to music.
/// Lets the user keep browsing artists/libraries with Play/Pause, Prev/Next, scrubbing, volume, Queue,
/// and one-click Expand into the full music player view.
struct MusicMiniBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var showQueuePopover = false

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
                        trackInfoButton(song: song)
                        Spacer(minLength: 16)
                        rightControls(song: song, controller: controller)
                    }

                    centerTransport(controller: controller)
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

    private func trackInfoButton(song: Movie) -> some View {
        Button {
            withAnimation(Theme.Motion.page) { model.isMusicPlayerExpanded = true }
        } label: {
            HStack(spacing: 12) {
                AsyncArtwork(
                    url: model.imageURL(song, .primary, height: 160),
                    blurHash: song.primaryBlurHash,
                    targetBlurHashSize: CGSize(width: 24, height: 24),
                    contentMode: .fill
                ) {
                    Theme.Colors.surfaceHover.overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.Colors.textTertiary)
                    )
                }
                .frame(width: 42, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.Colors.hairline, lineWidth: 0.7)
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(song.displayTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                    Text(trackSubtitle(for: song))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: 230, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open full music player")
    }

    private func trackSubtitle(for song: Movie) -> String {
        if model.musicQueue.count > 1,
           let idx = model.musicQueue.firstIndex(where: { $0.id == song.id }) {
            let elapsed = formatPlayerTime(model.musicController.displayedTime)
            let total = formatPlayerTime(model.musicController.duration)
            return "Track \(idx + 1) of \(model.musicQueue.count) · \(elapsed) / \(total)"
        }
        let elapsed = formatPlayerTime(model.musicController.displayedTime)
        let total = formatPlayerTime(model.musicController.duration)
        return "\(elapsed) / \(total)"
    }

    private func centerTransport(controller: PlayerController) -> some View {
        HStack(spacing: 16) {
            Button {
                model.playPreviousMusicTrack()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.previousMusicTrack == nil)
            .opacity(model.previousMusicTrack == nil ? 0.3 : 1)
            .help("Previous track")
            .accessibilityLabel("Previous track")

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

            Button {
                model.playNextMusicTrack()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.nextMusicTrack == nil)
            .opacity(model.nextMusicTrack == nil ? 0.3 : 1)
            .help("Next track")
            .accessibilityLabel("Next track")
        }
    }

    private func rightControls(song: Movie, controller: PlayerController) -> some View {
        @Bindable var bindableController = controller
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

            miniIconButton("music.note.list", isActive: showQueuePopover, help: "Queue") {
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

            miniIconButton("arrow.up.left.and.arrow.down.right", help: "Open full player") {
                withAnimation(Theme.Motion.page) { model.isMusicPlayerExpanded = true }
            }

            miniIconButton("xmark", help: "Stop playback") {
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
private struct MiniBarScrubber: View {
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
    }
}

/// Full-window Cinema Pure music player view expanded from `MusicMiniBar`.
/// Shares `model.musicController` so audio continues with zero gap; clicking `<` or pressing Escape
/// collapses smoothly back to the floating mini bar while music keeps playing.
struct ExpandedMusicPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isWindowFullScreen) private var isFullScreen
    let playback: Playback

    @State private var isOverlayHovered = false
    @State private var barHeight: CGFloat = 0
    @State private var isPopoverOpen = false

    var body: some View {
        let controller = model.musicController
        let song = playback.movie

        ZStack {
            Color.black.ignoresSafeArea()

            // Subtle ambient cover blur behind the full music player canvas.
            if let hash = song.primaryBlurHash, let blur = renderBlurHash(blurHash: hash, width: 32, height: 32) {
                Image(nsImage: blur)
                    .resizable()
                    .scaledToFill()
                    .opacity(0.28)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            // Large centered album artwork & title.
            VStack(spacing: 20) {
                AsyncArtwork(
                    url: model.imageURL(song, .primary, height: 700),
                    blurHash: song.primaryBlurHash,
                    targetBlurHashSize: CGSize(width: 32, height: 32),
                    contentMode: .fill
                ) {
                    Color.white.opacity(0.08).overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: 80))
                            .foregroundStyle(.white.opacity(0.4))
                    )
                }
                .frame(width: 340, height: 340)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.55), radius: 28, y: 12)

                VStack(spacing: 6) {
                    Text(song.displayTitle)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    if model.musicQueue.count > 1,
                       let idx = model.musicQueue.firstIndex(where: { $0.id == song.id }) {
                        Text("Track \(idx + 1) of \(model.musicQueue.count)")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                }
                .frame(maxWidth: 480)
            }
            .padding(.bottom, 120)
            .allowsHitTesting(false)

            PlayerControlsOverlay(
                movie: song,
                controller: controller,
                isVisible: true,
                onClose: {
                    withAnimation(Theme.Motion.page) { model.isMusicPlayerExpanded = false }
                },
                onToggleFullScreen: {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                },
                onToggleMiniPlayer: {
                    withAnimation(Theme.Motion.page) { model.isMusicPlayerExpanded = false }
                },
                episodeNavigation: EpisodeNavigation(
                    hasPrevious: model.previousMusicTrack != nil,
                    hasNext: model.nextMusicTrack != nil,
                    previousHelp: "Previous track",
                    nextHelp: "Next track",
                    onPrevious: { model.playPreviousMusicTrack() },
                    onNext: { model.playNextMusicTrack() }
                ),
                playbackQueue: model.musicQueue,
                onSelectQueueItem: { model.playMusicQueueItem($0) },
                headerLeadingInset: isFullScreen ? 0 : 62,
                isOverlayHovered: $isOverlayHovered,
                barHeight: $barHeight,
                isPopoverOpen: $isPopoverOpen
            )

            if controller.showInfoSheet {
                PlayerInfoSheet(movie: song, controller: controller)
                    .transition(Theme.Motion.panelTransition)
            }
        }
        .animation(Theme.Motion.panel, value: controller.showInfoSheet)
        .environment(\.colorScheme, .dark)
        .onKeyPress(.escape) {
            if controller.showInfoSheet {
                controller.showInfoSheet = false
            } else {
                withAnimation(Theme.Motion.page) { model.isMusicPlayerExpanded = false }
            }
            return .handled
        }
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
