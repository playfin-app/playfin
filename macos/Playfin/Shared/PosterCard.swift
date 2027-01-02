import SwiftUI

/// Minimal Cinema Pure movie poster: generous rounded corners, clean monochrome caption,
/// glass rim highlight and discreet bottom-right play button on hover.
struct PosterCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.removeFromCollection) private var removeFromCollection
    @Environment(\.folderSymbol) private var folderSymbol
    let movie: Movie
    /// Height requested from the server (chosen by the grid or row depending on the display size).
    var imageHeight: UInt32 = 600
    /// Shape imposed by the grid or row (same height for all its cards); otherwise the item's own.
    var aspectRatio: Double? = nil
    /// Second line under the image (the year, in a search). Empty: its place is kept, as for the other cards.
    var subtitle: String? = nil
    @State private var isHovered = false

    /// With what changed since the list was loaded (watched, position).
    private var current: Movie { model.changedItems[movie.id] ?? movie }

    private static let captionSpacing: CGFloat = 8
    private static let titleHeight: CGFloat = 16
    /// Everything under the image: fixed, so that a grid can work out its height (see `PosterGridLayout`).
    static let captionHeight = captionSpacing + titleHeight
    /// What `subtitle` adds to it.
    static let subtitleHeight: CGFloat = 18

    private var cardRatio: Double {
        aspectRatio ?? movie.cardAspectRatio
    }

    private var blurHashSize: CGSize {
        cardRatio >= 0.9 ? CGSize(width: 32, height: 32) : CGSize(width: 32, height: 48)
    }

    /// Square audio/music/audiobook cards align to the top so portrait covers (book titles) and
    /// artist photos (heads/faces) are never sliced at the top edge.
    private var artworkAlignment: Alignment {
        (cardRatio >= 0.9 || movie.isAudio || movie.isMusicArtist) ? .top : .center
    }

    private var placeholderSymbol: String {
        if movie.isMusicArtist { return "music.mic" }
        if movie.isMusicAlbum || movie.isMusicTrack { return "music.note" }
        if movie.isAudioBook { return "headphones" }
        if movie.isBook { return "book.closed" }
        return movie.isFolder ? folderSymbol : "film"
    }

    private var artwork: some View {
        AsyncArtwork(
            url: model.imageURL(movie, .primary, height: imageHeight),
            blurHash: model.blurHash(for: movie),
            targetBlurHashSize: blurHashSize,
            contentMode: .fill
        ) {
            Theme.Colors.surface.overlay(
                Image(systemName: placeholderSymbol)
                    .font(.system(size: 32))
                    .foregroundStyle(Theme.Colors.textTertiary)
            )
        }
        .artworkAlignment(artworkAlignment)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.captionSpacing) {
            ZStack {
                Color.clear
                    .aspectRatio(cardRatio, contentMode: .fit)
                    .overlay {
                        if movie.isPlaylist {
                            Theme.Colors.surface.overlay { PlaylistArtwork(playlist: movie) }
                        } else {
                            artwork
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                            .strokeBorder(
                                isHovered ? Theme.Colors.accent.opacity(0.72) : Theme.Colors.hairline,
                                lineWidth: isHovered ? 1.5 : 0.6
                            )
                    )
            }
            // Offline: whatever is not downloaded is dimmed, the rest stays sharp.
            .opacity(model.isServerUnreachable && !model.downloads.downloadedIds.contains(movie.id) ? 0.5 : 1.0)
            .overlay(alignment: .topLeading) { DownloadedBadge(itemId: movie.id).padding(8) }
            .overlay(alignment: .topTrailing) {
                if current.isWatched {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(Color.black.opacity(0.62))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))
                        )
                        .padding(8)
                        .accessibilityLabel("Watched")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isHovered {
                    PlayOverlayButton(item: current, size: 34)
                        .padding(10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .overlay(alignment: .bottom) {
                if let fraction = current.playbackFraction {
                    ProgressBar(fraction: fraction)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                }
            }
            .scaleEffect(isHovered ? 1.03 : 1)
            .animation(Theme.Motion.hover, value: isHovered)

            VStack(alignment: .leading, spacing: 0) {
                Text(movie.displayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .frame(height: Self.titleHeight)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                        .frame(height: Self.subtitleHeight, alignment: .bottom)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onAppear { model.requestFallbackArtwork(for: movie) }
        .contextMenu {
            Button(current.resumeSeconds > 0 ? "Resume playback" : "Play", systemImage: "play.fill") {
                model.play(current, fromStart: false)
            }
            if current.resumeSeconds > 0 {
                Button("Play from the beginning", systemImage: "arrow.counterclockwise") {
                    model.play(current, fromStart: true)
                }
            }
            Divider()
            // The server has no "watched" state for a list.
            if !movie.isPlaylist { WatchedMenuItems(movie: movie) }
            InstantMixMenuItem(item: movie)
            AddToListMenuItem(movie: movie)
            if let removeFromCollection {
                Button("Remove from this collection", systemImage: "minus.circle") { removeFromCollection(movie) }
            }
            if movie.isDirectlyPlayable, model.downloads.canDownload {
                if model.downloads.downloadedIds.contains(movie.id) {
                    Button("Delete download", systemImage: "trash") { model.downloads.remove(movie.id) }
                } else if !model.downloads.listedIds.contains(movie.id) {
                    Button("Download", systemImage: "arrow.down.circle") { model.downloads.download([movie]) }
                }
            }
            Divider()
            RouteLink(tr("Details"), value: Route.movie(movie.id))
        }
    }
}

/// "Mark as watched" / "Mark as unwatched" of the right-click menus. A started item (even a few minutes) can be
/// marked unwatched: its position is forgotten and it starts again from the beginning next time.
struct WatchedMenuItems: View {
    @Environment(AppModel.self) private var model
    let movie: Movie

    var body: some View {
        // The list may hold an older copy: the state shown is the latest known one.
        let current = model.movie(id: movie.id) ?? movie
        if !current.isWatched {
            Button(current.isAudio ? "Mark as listened" : "Mark as watched", systemImage: "checkmark.circle") {
                Task { await model.setWatched(current, watched: true) }
            }
        }
        if current.canMarkUnwatched {
            Button(current.isAudio ? "Mark as not listened" : "Mark as unwatched", systemImage: "circle") {
                Task { await model.setWatched(current, watched: false) }
            }
        }
    }
}

/// Razor-thin pure white Cinema Pure progress indicator.
struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        Capsule().fill(Color.white.opacity(0.24))
            .overlay(alignment: .leading) {
                Capsule().fill(Theme.Colors.accent).scaleEffect(x: max(0, min(1, fraction)), anchor: .leading)
            }
            .frame(height: 2.5)
    }
}
