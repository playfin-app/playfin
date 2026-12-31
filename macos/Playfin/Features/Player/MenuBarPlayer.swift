import SwiftUI

/// Small player of the menu bar, while music or an audiobook plays.
struct MenuBarPlayer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let song = model.musicPlayback?.movie {
            let controller = model.musicController
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    AsyncArtwork(
                        url: model.imageURL(song, .primary, height: 160), blurHash: model.blurHash(for: song),
                        targetBlurHashSize: CGSize(width: 24, height: 24), contentMode: .fill
                    ) {
                        Theme.Colors.surfaceHover.overlay(
                            Image(systemName: song.isAudioBook ? "headphones" : "music.note").foregroundStyle(Theme.Colors.textTertiary)
                        )
                    }
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.displayTitle).font(.system(size: 13.5, weight: .semibold)).lineLimit(2)
                        Text("\(formatPlayerTime(controller.displayedTime)) / \(formatPlayerTime(controller.duration))")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                MiniBarScrubber(controller: controller)
                HStack(spacing: 18) {
                    button("backward.end.fill", tr("Previous"), action: previous)
                    button(AppSettings.skipIcon(forward: false, seconds: controller.skipBackSeconds), tr("Skip back")) { controller.skipBack() }
                    button(controller.isPaused ? "play.fill" : "pause.fill", controller.isPaused ? tr("Play") : tr("Pause"), size: 20) {
                        controller.togglePlayPause()
                    }
                    button(AppSettings.skipIcon(forward: true, seconds: controller.skipForwardSeconds), tr("Skip forward")) { controller.skipForward() }
                    button("forward.end.fill", tr("Next"), action: next)
                }
                Divider()
                Button("Open Playfin") {
                    NSApp.activate()
                    if model.mainWindow?.isMiniaturized == true { model.mainWindow?.deminiaturize(nil) }
                    model.mainWindow?.makeKeyAndOrderFront(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .frame(width: 300)
        }
    }

    /// Chapters of a book in one file, otherwise songs or parts. Not the actions of the controller: SwiftUI does not see
    /// them change.
    private var hasChapters: Bool {
        model.musicPlayback?.movie.isAudioBook == true && model.musicController.chapters.count > 1
    }

    private var previous: (() -> Void)? {
        let controller = model.musicController
        if hasChapters { return controller.hasPreviousChapter ? { controller.previousChapter() } : nil }
        return model.previousMusicTrack != nil ? { model.playPreviousMusicTrack() } : nil
    }

    private var next: (() -> Void)? {
        let controller = model.musicController
        if hasChapters { return controller.hasNextChapter ? { controller.nextChapter() } : nil }
        return model.nextMusicTrack != nil ? { model.playNextMusicTrack() } : nil
    }

    /// `action` nil: nothing before or after.
    private func button(_ icon: String, _ help: String, size: CGFloat = 15, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .opacity(action == nil ? 0.3 : 1)
        .help(help)
        .accessibilityLabel(help)
    }
}

extension AppModel {
    /// The icon of the menu bar is there while something can be heard. Removed by hand (⌘ and drag): not shown again.
    var showsMenuBarPlayer: Bool {
        get { settings.values.menuBarPlayer && musicPlayback != nil }
        set {
            // Told also when the music stops, which is not a choice of the user.
            guard !newValue, musicPlayback != nil else { return }
            settings.values.menuBarPlayer = false
        }
    }
}
