import AppKit
import SwiftUI

/// Previous / next transport buttons (episodes for TV, chapters for audiobooks, tracks for music).
struct EpisodeNavigation {
    let hasPrevious: Bool
    let hasNext: Bool
    var previousHelp: String = tr("Previous episode (P)")
    var nextHelp: String = tr("Next episode (N)")
    let onPrevious: () -> Void
    let onNext: () -> Void
}

/// Player controls: header (close, title, full screen) and bottom tinted-glass panel
/// (tracks and options at the top right, seek bar, then transport and volume).
struct PlayerControlsOverlay: View {
    let movie: Movie
    @Bindable var controller: PlayerController
    let isVisible: Bool
    let onClose: () -> Void
    let onToggleFullScreen: () -> Void
    var onToggleMiniPlayer: () -> Void = {}
    /// Nil for a movie: no previous/next buttons.
    var episodeNavigation: EpisodeNavigation?
    /// Ordered audio tracks shown in the Queue popover for music and multi-part audiobooks.
    var playbackQueue: [Movie] = []
    var onSelectQueueItem: (Movie) -> Void = { _ in }
    /// Extra leading offset for the top-left close button when shown in a window whose traffic lights are visible.
    var headerLeadingInset: CGFloat = 0
    /// Intro, credits… spotted by the server: shown on the seek bar.
    var segments: [MediaSegment] = []
    /// Pictures shown above the seek bar.
    var trickplay: TrickplayPreview?
    /// Quality of the stream (nil: no choice, the file is on this Mac or it is music).
    var quality: StreamingQuality?
    var onSelectQuality: (StreamingQuality) -> Void = { _ in }
    @Binding var isOverlayHovered: Bool
    @Binding var barHeight: CGFloat
    /// A window (tracks, options) is open: the controls do not hide.
    @Binding var isPopoverOpen: Bool

    @State private var openPopover: PlayerPopoverKind?
    /// Optional: the rendering tests show the controls without it.
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        ZStack {
            // Discreet dark veils at the top and bottom: the text stays readable on a light picture.
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 120)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 200)
            }
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                header
                Spacer()
                bottomPanel
            }
        }
        .opacity(isVisible ? 1 : 0)
        .animation(Theme.Motion.controls, value: isVisible)
        .allowsHitTesting(isVisible)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Button(action: onClose) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(CinemaGlassCircle(borderOpacity: 0.22))
                    .contentShape(Circle())
            }
            .buttonStyle(PressableButtonStyle())
            .padding(.leading, headerLeadingInset)
            .help("Close the player")
            .accessibilityLabel("Close the player")

            Spacer()

            HStack(spacing: 10) {
                PlayerIconButton(systemImage: "pip.enter", help: tr("Picture in picture"), action: onToggleMiniPlayer)
                PlayerIconButton(systemImage: "arrow.up.left.and.arrow.down.right", help: tr("Full screen (F)"), action: onToggleFullScreen)
            }
        }
        // In the middle of the window: there are more buttons on the right than on the left.
        .overlay { headerTitle.padding(.horizontal, 96 + headerLeadingInset) }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .offset(y: isVisible ? 0 : -8)
    }

    private var headerTitle: some View {
        VStack(spacing: 2) {
            Text(movie.displayTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if let episode = movie.episodeSubtitle {
                Text(episode).font(.system(size: 12)).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
            } else if let meta = headerMetadata {
                Text(meta).font(.system(size: 12)).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 6)
    }

    private var headerMetadata: String? {
        let parts = [movie.isAudio ? nil : movie.resolutionBadge, movie.productionYear.map(String.init)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Unified Cinema Pure bottom dock

    /// Always on one line: an audiobook of more than 10 hours needs more than the usual width.
    private func timeLabel(_ time: String, minWidth: CGFloat, alignment: Alignment) -> some View {
        Text(time)
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.88))
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: minWidth, alignment: alignment)
    }

    private var bottomPanel: some View {
        VStack(spacing: 12) {
            if let chapter = currentChapterTitle {
                Text(chapter)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Seek bar with elapsed and remaining time
            HStack(spacing: 14) {
                timeLabel(formatPlayerTime(controller.displayedTime), minWidth: 58, alignment: .leading)
                PlayerScrubber(controller: controller, segments: segments, trickplay: trickplay)
                timeLabel("-" + formatPlayerTime(max(0, controller.duration - controller.displayedTime)),
                          minWidth: 66, alignment: .trailing)
            }

            // Left: volume · Center: transport · Right: integrated Audio, Subtitles & Options controls
            ZStack {
                HStack(spacing: 12) {
                    volumeControl
                    Spacer()
                    if let model { SleepTimerBadge(timer: model.sleepTimer) }
                    if controller.playbackSpeed != 1 {
                        Text(formatPlaybackSpeed(controller.playbackSpeed))
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(Color.white.opacity(0.16))
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7))
                            )
                    }
                    rightDockButtons
                        .onChange(of: openPopover) { _, value in isPopoverOpen = value != nil }
                }

                HStack(spacing: 22) {
                    if let nav = episodeNavigation {
                        transportButton("backward.end.fill", size: 15, help: nav.previousHelp, action: nav.onPrevious)
                            .disabled(!nav.hasPrevious)
                            .opacity(nav.hasPrevious ? 1 : 0.32)
                    }
                    transportButton(
                        AppSettings.skipIcon(forward: false, seconds: controller.skipBackSeconds), size: 20,
                        help: tr("Skip back \(controller.skipBackSeconds) seconds (←)")
                    ) { controller.skipBack() }

                    Button {
                        controller.togglePlayPause()
                    } label: {
                        Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(.black)
                            .offset(x: controller.isPaused ? 1 : 0)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(.white))
                            .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help(controller.isPaused ? "Play (Space)" : "Pause (Space)")
                    .accessibilityLabel(controller.isPaused ? "Play" : "Pause")

                    transportButton(
                        AppSettings.skipIcon(forward: true, seconds: controller.skipForwardSeconds), size: 20,
                        help: tr("Skip forward \(controller.skipForwardSeconds) seconds (→)")
                    ) { controller.skipForward() }
                    if let nav = episodeNavigation {
                        transportButton("forward.end.fill", size: 15, help: nav.nextHelp, action: nav.onNext)
                            .disabled(!nav.hasNext)
                            .opacity(nav.hasNext ? 1 : 0.32)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(GlassPanel(cornerRadius: 24))
        // Total dock height: subtitles and the "Next episode" card sit comfortably above it.
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { barHeight = geo.size.height + 28 }
                .onChange(of: geo.size.height) { _, height in barHeight = height + 28 }
        })
        .onHover { isOverlayHovered = $0 }
        .frame(maxWidth: 820)
        .padding(.horizontal, 28)
        .padding(.bottom, 26)
        .offset(y: isVisible ? 0 : 10)
    }

    private var rightDockButtons: some View {
        HStack(spacing: 6) {
            if movie.isAudio {
                if let model, movie.isMusicTrack {
                    Button { model.showsLyrics.toggle() } label: {
                        PlayerDockIcon(systemImage: "quote.bubble", isOn: model.showsLyrics)
                    }
                    .buttonStyle(.plain)
                    .help("Lyrics")
                    .accessibilityLabel("Lyrics")
                }
                if movie.isAudioBook || !controller.chapters.isEmpty {
                    PlayerDockPopoverButton(
                        systemImage: "list.bullet", help: tr("Chapters"), kind: .chapters, openPopover: $openPopover
                    ) {
                        ChaptersPopover(controller: controller, close: { openPopover = nil })
                    }
                }
                if movie.isAudioBook, model != nil {
                    PlayerDockPopoverButton(
                        systemImage: "bookmark", help: tr("Bookmarks"), kind: .bookmarks, openPopover: $openPopover
                    ) {
                        BookmarksPopover(close: { openPopover = nil })
                    }
                }
                if movie.isMusicTrack || playbackQueue.count > 1 {
                    PlayerDockPopoverButton(
                        systemImage: "music.note.list", help: tr("Queue"), kind: .queue, openPopover: $openPopover
                    ) {
                        QueuePopover(
                            items: playbackQueue.isEmpty ? [movie] : playbackQueue,
                            currentItemId: movie.id,
                            onSelect: { item in
                                onSelectQueueItem(item)
                                openPopover = nil
                            }
                        )
                    }
                }
                if movie.isMusicTrack, model != nil {
                    PlayerDockPopoverButton(
                        systemImage: "slider.horizontal.3", help: tr("Music options"), kind: .music, openPopover: $openPopover
                    ) {
                        MusicOptions(song: movie)
                    }
                }
            } else {
                PlayerDockPopoverButton(
                    systemImage: "waveform", help: tr("Audio track"), kind: .audio, openPopover: $openPopover
                ) {
                    VStack(spacing: 0) {
                        TrackPopover(kind: .audio, groups: controller.audioGroups, isActive: true,
                                     onSelect: { controller.selectAudio(id: $0) }, onDisable: nil)
                        if let model { SoundOptions(settings: model.settings, controller: controller) }
                    }
                }
                PlayerDockPopoverButton(
                    systemImage: controller.selectedSubtitleId != nil ? "captions.bubble.fill" : "captions.bubble",
                    help: tr("Subtitles"), kind: .subtitles, openPopover: $openPopover
                ) {
                    VStack(spacing: 0) {
                        TrackPopover(kind: .subtitles, groups: controller.subtitleGroups,
                                     isActive: controller.selectedSubtitleId != nil,
                                     onSelect: { controller.selectSubtitle(id: $0) },
                                     onDisable: { controller.selectSubtitle(id: nil) },
                                     onSettings: {
                                         openPopover = nil
                                         controller.showSubtitleSettings = true
                                     })
                        SecondSubtitlesPicker(controller: controller)
                        FindSubtitlesButton(access: model?.playerSubtitleSearch ?? .unavailable) {
                            openPopover = nil
                            controller.showSubtitleSearch = true
                        }
                    }
                }
            }
            // In a group, always: it must be possible to leave it, even without the network.
            if let model, !movie.isAudio, model.client != nil, !model.isServerUnreachable || model.together.group != nil {
                PlayerDockPopoverButton(
                    systemImage: model.together.group != nil ? "person.2.fill" : "person.2", help: tr("Watch together"), kind: .together,
                    openPopover: $openPopover
                ) {
                    TogetherPanel(video: (movie: movie, seconds: { [controller] in controller.currentTime }))
                        .padding(18)
                        .frame(width: 320)
                }
            }
            PlayerDockPopoverButton(systemImage: "ellipsis", help: tr("Options"), kind: .options, openPopover: $openPopover) {
                OptionsPopover(controller: controller, movie: movie, isAudio: movie.isAudio, quality: quality, onSelectQuality: { value in
                    openPopover = nil
                    onSelectQuality(value)
                }, close: { openPopover = nil })
            }
        }
    }

    private var currentChapterTitle: String? {
        guard controller.chapters.count > 1 else { return nil }
        return controller.chapters.last { $0.timeSeconds <= controller.displayedTime + 0.5 }?.title
    }

    private var volumeControl: some View {
        HStack(spacing: 10) {
            Button {
                controller.toggleMute()
            } label: {
                let icon = (controller.isMuted || controller.volume == 0)
                    ? "speaker.slash.fill"
                    : (controller.volume < 50 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 20)
            }
            .buttonStyle(.plain)
            .help("Mute or unmute (M)")
            .accessibilityLabel("Sound")

            PlayerVolumeSlider(value: $controller.volume)
                .frame(width: 84)
        }
    }

    private func transportButton(_ systemImage: String, size: CGFloat, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Tinted glass

/// Luminous top-lit Liquid Glass panel for the floating player dock and Up Next card.
struct GlassPanel: View {
    var cornerRadius: CGFloat = 24

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.10), Color.black.opacity(0.32)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.30), Color.white.opacity(0.10)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(color: .black.opacity(0.45), radius: 26, y: 10)
            .environment(\.colorScheme, .dark)
    }
}

struct GlassCapsule: View {
    var tint: Color?

    var body: some View {
        CinemaGlassCapsule(tint: tint ?? Color.white.opacity(0.10), borderOpacity: 0.28, shadowRadius: 12)
    }
}

/// Custom monochrome volume slider matching `PlayerScrubber` (thin white bar + crisp white dot).
struct PlayerVolumeSlider: View {
    @Binding var value: Double
    @State private var isHovered = false
    @State private var isDragging = false

    private let trackHeight: CGFloat = 3
    private let thumbSize: CGFloat = 11

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fraction = min(max(value / 100, 0), 1)
            let active = isHovered || isDragging

            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.24)).frame(height: trackHeight)
                Capsule().fill(Color.white).frame(width: width * fraction, height: trackHeight)
                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.4), radius: 3)
                    .scaleEffect(active ? 1.1 : 0.92)
                    .animation(Theme.Motion.hover, value: active)
                    .offset(x: min(max(width * fraction - thumbSize / 2, 0), width - thumbSize))
                    .transaction { $0.animation = nil }
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        isDragging = true
                        let f = min(max(drag.location.x / width, 0), 1)
                        value = f * 100
                    }
                    .onEnded { _ in isDragging = false }
            )
        }
        .frame(height: 20)
        .volumeAccessibility($value)
    }
}

extension View {
    /// Read and changed by VoiceOver like a slider of the system.
    func volumeAccessibility(_ value: Binding<Double>) -> some View {
        accessibilityElement()
            .accessibilityLabel("Volume")
            .accessibilityValue("\(Int(value.wrappedValue)) percent")
            .accessibilityAdjustableAction { direction in
                value.wrappedValue = min(max(value.wrappedValue + (direction == .increment ? 5 : -5), 0), 100)
            }
    }

    func positionAccessibility(_ controller: PlayerController) -> some View {
        accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue(formatPlayerTime(controller.displayedTime))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: controller.skipForward()
                case .decrement: controller.skipBack()
                @unknown default: break
                }
            }
    }
}

/// Round frosted Liquid Glass player icon (PiP, full screen).
struct PlayerIconLabel: View {
    let systemImage: String
    var isActive = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(isActive ? Color.black : Color.white)
            .frame(width: 36, height: 36)
            .background {
                if isActive {
                    Circle().fill(Color.white)
                } else {
                    CinemaGlassCircle(borderOpacity: 0.22)
                }
            }
            .contentShape(Circle())
    }
}

struct PlayerIconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { PlayerIconLabel(systemImage: systemImage) }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(help)
    }
}

// MARK: - Playback bar

/// What the seek bar previews: another instant, or the first pictures of the video, ask for a sheet.
private struct PreviewedInstant: Equatable {
    let seconds: Double?
    let info: TrickplayInfo?
}

/// Places the bubble just above the seek bar, centred on the mouse but kept inside the bar (it is wide with a picture or
/// a chapter name).
struct ScrubberBubbleLayout: Layout {
    let x: CGFloat
    static let gap: CGFloat = 6

    static func leading(x: CGFloat, bubbleWidth: CGFloat, barWidth: CGFloat) -> CGFloat {
        min(max(x - bubbleWidth / 2, 0), max(barWidth - bubbleWidth, 0))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let width = subview.sizeThatFits(.unspecified).width
            let leading = Self.leading(x: x, bubbleWidth: width, barWidth: bounds.width)
            subview.place(at: CGPoint(x: bounds.minX + leading, y: bounds.minY - Self.gap), anchor: .bottomLeading, proposal: .unspecified)
        }
    }
}

/// Picture of the instant under the mouse. Its place is kept while it loads: the bubble does not jump.
private struct ScrubberThumbnail: View {
    let image: CGImage?
    let size: CGSize

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9))
        .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
    }
}

/// Seek bar: fixed height (nothing moves on hover), picture and time under the mouse, already-loaded area,
/// and the chosen position stays displayed while mpv reaches the target (no visual step back).
struct PlayerScrubber: View {
    @Bindable var controller: PlayerController
    var segments: [MediaSegment] = []
    /// Nil in the small window: no room for a picture.
    var trickplay: TrickplayPreview?
    /// Not private: a rendering test puts the mouse on the bar.
    @State var hoverX: CGFloat?
    @State private var dragFraction: Double?

    private let trackHeight: CGFloat = 3.5
    private let thumbSize: CGFloat = 13

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fraction = dragFraction ?? controller.displayedFraction
            let buffered = controller.bufferedFraction
            let isActive = hoverX != nil || dragFraction != nil

            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22)).frame(height: trackHeight)
                Capsule().fill(Color.white.opacity(0.32)).frame(width: width * buffered, height: trackHeight)
                // Intro, credits, recap: a lighter band (hidden by the progress once played).
                ForEach(ScrubberMarks.segmentRanges(segments, duration: controller.duration), id: \.self) { range in
                    Capsule().fill(Color.white.opacity(0.55))
                        .frame(width: max(2, width * (range.end - range.start)), height: trackHeight)
                        .offset(x: width * range.start)
                }
                Capsule().fill(Theme.Colors.accent).frame(width: width * fraction, height: trackHeight)
                // Chapters: small gaps in the bar.
                ForEach(ScrubberMarks.chapterFractions(controller.chapters, duration: controller.duration), id: \.self) { mark in
                    Rectangle().fill(Color.black.opacity(0.7))
                        .frame(width: 2, height: trackHeight)
                        .offset(x: width * mark - 1)
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.45), radius: 4)
                    .scaleEffect(isActive ? 1.05 : 0.78)
                    .opacity(isActive ? 1 : 0.94)
                    // Only the appearance and the size are animated; the position follows the cursor without delay.
                    .animation(Theme.Motion.hover, value: isActive)
                    .offset(x: min(max(width * fraction - thumbSize / 2, 0), width - thumbSize))
                    .transaction { $0.animation = nil }
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if let bubbleX = dragFraction.map({ $0 * width }) ?? hoverX, controller.duration > 0 {
                    let seconds = min(max(bubbleX / width, 0), 1) * controller.duration
                    let name = ScrubberMarks.label(at: seconds, chapters: controller.chapters, segments: segments)
                    ScrubberBubbleLayout(x: bubbleX) {
                        VStack(spacing: 6) {
                            if let trickplay, let size = trickplay.displaySize {
                                ScrubberThumbnail(image: trickplay.thumbnail(at: seconds), size: size)
                            }
                            Text(name.map { "\($0) · \(formatPlayerTime(seconds))" } ?? formatPlayerTime(seconds))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(GlassCapsule())
                        }
                    }
                    .allowsHitTesting(false)
                    .transaction { $0.animation = nil }
                }
            }
            // Follows the position and not the mouse events: the picture also comes when the server answers, or when the
            // duration is known, with the mouse already there and still.
            .onChange(of: PreviewedInstant(
                seconds: (dragFraction ?? hoverX.map { $0 / width }).map { $0 * controller.duration }, info: trickplay?.info
            ), initial: true) { _, instant in
                if let seconds = instant.seconds { trickplay?.request(at: seconds) } else { trickplay?.hoverEnded() }
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point):
                    hoverX = min(max(point.x, 0), width)
                case .ended:
                    hoverX = nil
                }
            }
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
        .frame(height: 22)
        .positionAccessibility(controller)
    }
}

// MARK: - Tracks and options (windows that open upwards)

enum PlayerPopoverKind: Hashable { case audio, subtitles, chapters, bookmarks, queue, music, together, options }

/// Icon of the bottom dock: black on white while it is on.
struct PlayerDockIcon: View {
    let systemImage: String
    let isOn: Bool
    @State private var isHovered = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(isOn ? Color.black : Color.white.opacity(isHovered ? 1 : 0.85))
            .frame(width: 34, height: 34)
            .background(Circle().fill(isOn ? Color.white : (isHovered ? Color.white.opacity(0.14) : Color.clear)))
            .contentShape(Circle())
            .animation(Theme.Motion.hover, value: isHovered)
            .animation(Theme.Motion.hover, value: isOn)
            .onHover { isHovered = $0 }
    }
}

/// Monochrome icon button integrated directly inside the bottom glass dock (Audio, Subtitles, Options).
struct PlayerDockPopoverButton<Content: View>: View {
    let systemImage: String
    let help: String
    let kind: PlayerPopoverKind
    @Binding var openPopover: PlayerPopoverKind?
    @ViewBuilder let content: () -> Content

    var body: some View {
        let isOpen = openPopover == kind
        Button {
            openPopover = isOpen ? nil : kind
        } label: {
            PlayerDockIcon(systemImage: systemImage, isOn: isOpen)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .popover(
            isPresented: Binding(get: { openPopover == kind }, set: { if !$0, openPopover == kind { openPopover = nil } }),
            arrowEdge: .top
        ) {
            content()
                .environment(\.colorScheme, .dark)
        }
    }
}

/// Tracks window in two pages: first the languages (and "Off"), then, after a click on a language,
/// a page with only its tracks and a back arrow.
struct TrackPopover: View {
    let kind: TrackMenu.Kind
    let groups: [LanguageGroup]
    var isActive: Bool
    let onSelect: (Int) -> Void
    let onDisable: (() -> Void)?
    /// Gear at the top right: opens the subtitle settings panel (nil: no gear, e.g. for the audio).
    var onSettings: (() -> Void)?
    /// Language opened. Only its code: the group itself is read again from `groups` at each display, so the
    /// tick follows a new choice at once (a copy kept here stayed on the old selection).
    @State private var languageId: String?

    private var language: LanguageGroup? {
        languageId.flatMap { id in groups.first { $0.id == id } }
    }

    var body: some View {
        ZStack {
            if let language {
                tracksPage(language)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                languagesPage
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .frame(width: 300)
        .clipped()
        .animation(Theme.Motion.standard, value: languageId)
    }

    private var languagesPage: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(kind == .audio ? "Audio" : "Subtitles")
                    .font(.headline)
                Spacer()
                if let onSettings {
                    Button(action: onSettings) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Subtitle settings")
                    .accessibilityLabel("Subtitle settings")
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
            if let onDisable {
                row(title: tr("Off"), selected: !isActive, trailingChevron: false) { onDisable() }
            }
            if groups.isEmpty {
                Text(kind == .audio ? "No audio track" : "No subtitles")
                    .foregroundStyle(.secondary)
                    .padding(12)
            }
            scrollList(count: groups.count) {
                ForEach(groups) { group in
                    row(
                        title: group.name,
                        detail: group.choices.count > 1 ? tr("\(group.choices.count) tracks") : group.choices.first?.label ?? "",
                        selected: group.choices.contains(where: \.isSelected),
                        trailingChevron: true
                    ) { languageId = group.id }
                }
            }
        }
    }

    private func tracksPage(_ group: LanguageGroup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                languageId = nil
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.callout.bold())
                    Text(group.name).font(.headline)
                    Spacer()
                }
                .contentShape(Rectangle())
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to languages")
            scrollList(count: group.choices.count) {
                ForEach(group.choices) { choice in
                    row(title: choice.label, detail: choice.detail, selected: choice.isSelected, trailingChevron: false) {
                        onSelect(choice.id)
                    }
                }
            }
        }
    }

    /// Number of rows visible at once; beyond that, the list scrolls.
    private static let visibleRows = 5
    /// Fixed height of a row: allows limiting the list to exactly `visibleRows` rows.
    private static let rowHeight: CGFloat = 44
    private static let rowSpacing: CGFloat = 2

    /// List that stops at five rows and scrolls beyond (otherwise it would take the whole window height).
    @ViewBuilder
    private func scrollList<Rows: View>(count: Int, @ViewBuilder rows: () -> Rows) -> some View {
        if count > 0 {
            ScrollView {
                VStack(alignment: .leading, spacing: Self.rowSpacing) { rows() }
            }
            .frame(height: CGFloat(min(count, Self.visibleRows)) * (Self.rowHeight + Self.rowSpacing) - Self.rowSpacing)
        }
    }

    private func row(
        title: String, detail: String = "", selected: Bool, trailingChevron: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.caption.bold())
                    .opacity(selected ? 1 : 0)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(selected ? .semibold : .regular).lineLimit(1)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                if trailingChevron {
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .padding(.horizontal, 12)
            .frame(height: Self.rowHeight)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.white.opacity(0.08) : .clear))
        }
        .buttonStyle(.plain)
    }
}

/// Subtitle settings panel, in the centre of the player like "Stream details" (gear of the subtitles window):
/// size, colour and background (saved, the same as in Settings) and the delay of each track on screen (this video).
struct SubtitleSettingsSheet: View {
    @Bindable var controller: PlayerController
    @Bindable var settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Subtitle settings")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    controller.showSubtitleSettings = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .help("Close (Esc)")
            }
            Divider()
            section(tr("Size")) {
                Picker("Size", selection: $settings.values.subtitleSize) {
                    Text("Extra small").tag("xsmall"); Text("Small").tag("small"); Text("Medium").tag("medium"); Text("Large").tag("large")
                }
            }
            section(tr("Colour")) {
                Picker("Colour", selection: $settings.values.subtitleColor) {
                    Text("White").tag("white"); Text("Yellow").tag("yellow"); Text("Green").tag("green")
                }
            }
            section(tr("Background")) {
                Picker("Background", selection: $settings.values.subtitleBackground) {
                    Text("None").tag("none"); Text("Translucent").tag("translucent"); Text("Black").tag("black")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Delay").font(.subheadline.weight(.semibold))
                if let first = controller.selectedSubtitleId {
                    let second = controller.selectedSecondSubtitleId
                    SubtitleDelayRow(controller: controller, id: first, place: second == nil ? nil : tr("At the bottom"))
                    if let second { SubtitleDelayRow(controller: controller, id: second, place: tr("At the top")) }
                    Text(second == nil ? "For these subtitles, in this video only." : "Each one has its own delay, for this video only.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Turn the subtitles on to set their delay.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(22)
        .frame(width: 420)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(.regularMaterial)
                .shadow(radius: 30)
        )
        .environment(\.colorScheme, .dark)
        .onChange(of: settings.values.subtitleSize) { _, _ in controller.applySubtitleStyle(settings.values) }
        .onChange(of: settings.values.subtitleColor) { _, _ in controller.applySubtitleStyle(settings.values) }
        .onChange(of: settings.values.subtitleBackground) { _, _ in controller.applySubtitleStyle(settings.values) }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder picker: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            picker()
                .labelsHidden()
                .pickerStyle(.segmented)
        }
    }
}

/// Delay of one of the tracks on screen.
private struct SubtitleDelayRow: View {
    let controller: PlayerController
    let id: Int
    /// Nil: there is no other one.
    let place: String?

    private var name: String {
        TrackGrouping.name(forLanguage: TrackGrouping.languageCode(controller.subtitleTracks.first { $0.id == id }?.language))
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                if let place { Text(place).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Kept pressed, they go on: several seconds take many steps.
            Group {
                Button { controller.adjustSubtitleDelay(of: id, by: -0.1) } label: { Image(systemName: "minus").frame(width: 12, height: 14) }
                    .help("Subtitles earlier (0.1 s)")
                    .accessibilityLabel("Subtitles earlier (0.1 s)")
                Text(SubtitleStyle.delayLabel(controller.subtitleDelays[id])).monospacedDigit().frame(width: 60)
                Button { controller.adjustSubtitleDelay(of: id, by: 0.1) } label: { Image(systemName: "plus").frame(width: 12, height: 14) }
                    .help("Subtitles later (0.1 s)")
                    .accessibilityLabel("Subtitles later (0.1 s)")
            }
            .buttonRepeatBehavior(.enabled)
            Button("Reset") { controller.setSubtitleDelay(of: id, to: 0) }.disabled(controller.subtitleDelays[id] == 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel([name, place].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Dedicated Chapters popover for audiobooks (and any audio file with embedded chapters).
struct ChaptersPopover: View {
    @Bindable var controller: PlayerController
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Chapters")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                if !controller.chapters.isEmpty {
                    Text("\(controller.chapters.count)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)

            if controller.chapters.isEmpty {
                Text("No chapters in this file")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(controller.chapters.enumerated()), id: \.element.id) { offset, chapter in
                            let isCurrent = controller.currentChapterIndex == offset
                            Button {
                                controller.jumpToChapter(chapter.index)
                                close()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 14)
                                        .opacity(isCurrent ? 1 : 0)
                                    Text(chapter.title)
                                        .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(formatPlayerTime(chapter.timeSeconds))
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(isCurrent ? .white.opacity(0.9) : .secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isCurrent ? Color.white.opacity(0.12) : .clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
        .padding(12)
        .frame(width: 320)
    }
}

/// Queue popover for music albums, playlists, and multi-part audiobooks.
struct QueuePopover: View {
    let items: [Movie]
    let currentItemId: String
    let onSelect: (Movie) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Queue")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text(items.count == 1 ? "1 track" : "\(items.count) tracks")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let isCurrent = item.id == currentItemId
                        Button {
                            if !isCurrent { onSelect(item) }
                        } label: {
                            HStack(spacing: 10) {
                                Group {
                                    if isCurrent {
                                        Image(systemName: "speaker.wave.2.fill")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.white)
                                    } else {
                                        RowNumber(index + 1, size: 11.5)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: RowNumber.width(upTo: items.count, size: 11.5, atLeast: 20), alignment: .center)

                                Text(item.displayTitle)
                                    .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                Spacer(minLength: 8)

                                if let duration = Self.trackDuration(item) {
                                    Text(duration)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(isCurrent ? .white.opacity(0.9) : .secondary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isCurrent ? Color.white.opacity(0.12) : .clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(12)
        .frame(width: 340)
    }

    private static func trackDuration(_ item: Movie) -> String? {
        guard let ticks = item.runTimeTicks, ticks > 0 else { return nil }
        return formatPlayerTime(Double(ticks) / ticksPerSecond)
    }
}

/// Options window: speed, aspect ratio (video only), chapters (video only), and playback information.
struct OptionsPopover: View {
    @Bindable var controller: PlayerController
    var movie: Movie?
    var isAudio = false
    /// Nil: no choice of quality.
    var quality: StreamingQuality?
    var onSelectQuality: (StreamingQuality) -> Void = { _ in }
    let close: () -> Void
    @Environment(AppModel.self) private var model: AppModel?

    private static let aspectOptions: [(label: String, value: String)] = [
        (tr("Original"), "-1"), ("16:9", "16:9"), ("2.35:1", "2.35:1"), (tr("Fill"), "zoom")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // A group watches at the usual speed.
            if controller.groupControls == nil {
            VStack(alignment: .leading, spacing: 8) {
                Text("Speed")
                    .font(.headline)
                    .foregroundStyle(.white)
                PopoverSegmentedBar(
                    options: PlaybackSpeeds.all.map { (formatPlaybackSpeed($0), $0) },
                    selection: controller.playbackSpeed,
                    onSelect: { controller.setSpeed($0) }
                )
            }
            }
            if !isAudio {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Picture")
                        .font(.headline)
                        .foregroundStyle(.white)
                    PopoverSegmentedBar(
                        options: Self.aspectOptions,
                        selection: controller.isZoomed ? "zoom" : controller.currentAspectRatio,
                        onSelect: { value in
                            if value == "zoom" {
                                if !controller.isZoomed { controller.toggleZoom() }
                            } else {
                                controller.setAspectRatio(value)
                            }
                        }
                    )
                }
            }
            if !isAudio, let quality {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Quality")
                        .font(.headline)
                        .foregroundStyle(.white)
                    PopoverSegmentedBar(
                        options: StreamingQuality.allCases.map { ($0.label, $0) },
                        selection: quality,
                        onSelect: onSelectQuality
                    )
                    Text(quality.explanation)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let model, let movie {
                SleepTimerSection(
                    timer: model.sleepTimer, movie: movie, hasChapters: movie.isAudioBook && controller.chapters.count > 1
                )
            }
            if !isAudio && !controller.chapters.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Chapters")
                        .font(.headline)
                        .foregroundStyle(.white)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(controller.chapters) { chapter in
                                Button {
                                    controller.jumpToChapter(chapter.index)
                                    close()
                                } label: {
                                    HStack {
                                        Text(chapter.title).lineLimit(1)
                                        Spacer()
                                        Text(formatPlayerTime(chapter.timeSeconds))
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 130)
                }
            }
            Divider().overlay(Theme.Colors.hairline)
            VStack(alignment: .leading, spacing: 8) {
                if !isAudio, let movie {
                    actionRow(tr("Take a picture of the video (⇧S)"), systemImage: "camera") {
                        controller.capture(title: movie.captureTitle, withSubtitles: true)
                        close()
                    }
                }
                actionRow(tr("Stream details"), systemImage: "info.circle") {
                    controller.showInfoSheet.toggle()
                    close()
                }
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private func actionRow(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Under the audio tracks: the voices of this video, and the night mode, kept for the next ones.
struct SoundOptions: View {
    @Bindable var settings: SettingsModel
    @Bindable var controller: PlayerController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(Theme.Colors.hairline)
            Text("Voices").font(.headline).foregroundStyle(.white)
            if controller.hasVoiceChannel {
                PopoverSegmentedBar(options: SoundText.voices, selection: controller.voices, onSelect: { controller.voices = $0 })
                note(tr("Louder voices, quieter music and effects. For this video only."))
            } else {
                note(tr("The voices of this track are mixed with the rest and cannot be brought out. It takes a 5.1 or 7.1 track."))
            }
            Toggle(isOn: $settings.values.nightMode) {
                Text("Night mode").font(.headline).foregroundStyle(.white)
                note(SoundText.nightMode)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(.top, 4)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
        .frame(width: 300)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.white.opacity(0.62)).fixedSize(horizontal: false, vertical: true)
    }
}

/// Texts of the sound settings.
enum SoundText {
    static let voices: [(label: String, value: String)] = [(tr("As mixed"), "off"), (tr("Clearer"), "light"), (tr("Much clearer"), "strong")]
    static let nightMode = tr("Loud scenes and bass quieter. Works best with Dolby Digital sound.")
}

/// Under the subtitles: other ones to show at the same time, at the top of the picture. By language, then the exact track.
struct SecondSubtitlesPicker: View {
    let controller: PlayerController

    var body: some View {
        let groups = controller.secondSubtitleGroups
        if controller.selectedSubtitleId != nil, !groups.isEmpty || controller.hasPictureSubtitles {
            VStack(alignment: .leading, spacing: 8) {
                Divider().overlay(Theme.Colors.hairline)
                Text("Second subtitles").font(.headline).foregroundStyle(.white)
                if !groups.isEmpty { menu(groups) }
                Text(controller.hasPictureSubtitles
                    ? "Shown at the top of the picture. Those made of pictures (PGS, DVD) cannot be second." : "Shown at the top of the picture.")
                    .font(.caption).foregroundStyle(.white.opacity(0.62)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
            .frame(width: 300)
        }
    }

    private func menu(_ groups: [LanguageGroup]) -> some View {
        Menu {
            choice(tr("None"), id: nil)
            Divider()
            ForEach(groups) { group in
                if group.choices.count == 1, let only = group.choices.first {
                    choice(group.name, id: only.id)
                } else {
                    Menu(group.name) {
                        ForEach(SecondSubtitleText.titles(of: group), id: \.id) { choice($0.title, id: $0.id) }
                    }
                }
            }
        } label: {
            Text(SecondSubtitleText.current(controller.selectedSecondSubtitleId, in: groups)).lineLimit(1)
        }
        .accessibilityLabel("Second subtitles")
    }

    /// In a menu, a toggle is a line with a tick.
    private func choice(_ title: String, id: Int?) -> some View {
        Toggle(title, isOn: Binding(
            get: { controller.selectedSecondSubtitleId == id }, set: { _ in controller.selectSecondSubtitle(id: id) }
        ))
    }
}

/// Names of the second subtitles (pure functions, tested).
enum SecondSubtitleText {
    /// Kind, title and format: several tracks of a language often have the same kind. Still the same, they are numbered.
    static func titles(of group: LanguageGroup) -> [(id: Int, title: String)] {
        let names = group.choices.map { $0.detail.isEmpty ? $0.label : "\($0.label) · \($0.detail)" }
        return group.choices.enumerated().map { index, choice in
            let name = names[index]
            guard names.filter({ $0 == name }).count > 1 else { return (choice.id, name) }
            return (choice.id, "\(name) (\(names[...index].filter { $0 == name }.count))")
        }
    }

    static func current(_ id: Int?, in groups: [LanguageGroup]) -> String {
        guard let id, let group = groups.first(where: { $0.choices.contains { $0.id == id } }) else { return tr("None") }
        guard group.choices.count > 1, let title = titles(of: group).first(where: { $0.id == id })?.title else { return group.name }
        return "\(group.name) · \(title)"
    }
}

/// Monochrome Cinema Pure segmented selector that always fits cleanly inside its popover width
/// without overflowing or clipping on macOS.
struct PopoverSegmentedBar<Value: Equatable>: View {
    let options: [(label: String, value: Value)]
    let selection: Value
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = option.value == selection
                Button {
                    onSelect(option.value)
                } label: {
                    Text(option.label)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.black : Color.white.opacity(0.84))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? Color.white : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
                )
        )
    }
}

/// Type shared by the tracks windows.
enum TrackMenu {
    enum Kind { case audio, subtitles }
}

// MARK: - Picture in picture

/// Controls of the small floating window: close and back to the big player at the top, play / pause in the
/// centre, the seek bar at the bottom.
struct MiniPlayerControls: View {
    @Bindable var controller: PlayerController
    let isVisible: Bool
    let onClose: () -> Void
    let onExit: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).allowsHitTesting(false)
            VStack {
                HStack {
                    PlayerIconButton(systemImage: "xmark", help: tr("Close the player"), action: onClose)
                    Spacer()
                    PlayerIconButton(systemImage: "pip.exit", help: tr("Back to the big player"), action: onExit)
                }
                Spacer()
                PlayerScrubber(controller: controller)
            }
            .padding(10)

            Button {
                controller.togglePlayPause()
            } label: {
                Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(.white))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help(controller.isPaused ? "Play (Space)" : "Pause (Space)")
        }
        .opacity(isVisible ? 1 : 0)
        .animation(Theme.Motion.controls, value: isVisible)
        .allowsHitTesting(isVisible)
    }
}

// MARK: - Click on the video

/// Transparent area that receives the clicks on the video. Counts the clicks itself (see `VideoClick`): two
/// SwiftUI tap gestures would fire the single click on each click of a double click (3 toggles: paused), and
/// the macOS count follows the system setting, too slow here.
struct VideoClickArea: NSViewRepresentable {
    /// Picture in picture: the video moves the window (no title bar to grab); a click without moving still pauses.
    var dragsWindow = false
    let onClick: (VideoClick) -> Void

    func makeNSView(context: Context) -> ClickView {
        let view = ClickView()
        view.onClick = onClick
        view.dragsWindow = dragsWindow
        return view
    }

    func updateNSView(_ view: ClickView, context: Context) {
        view.onClick = onClick
        view.dragsWindow = dragsWindow
    }

    final class ClickView: NSView {
        var onClick: ((VideoClick) -> Void)?
        var dragsWindow = false
        private var clickCount = 0
        private var lastClick: TimeInterval = -.infinity

        override func mouseDown(with event: NSEvent) {
            if dragsWindow, let window {
                let origin = window.frame.origin
                window.performDrag(with: event) // returns when the button is released
                if window.frame.origin != origin { return }
            }
            clickCount = VideoClick.clickCount(after: clickCount, interval: event.timestamp - lastClick)
            lastClick = event.timestamp
            let action = VideoClick.action(forClickCount: clickCount)
            if action != .ignore { onClick?(action) }
        }
    }
}
