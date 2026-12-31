import SwiftUI

/// Proposal 1 (Apple Music style) artist detail page: clean artist header followed by stacked album rows,
/// each pairing the square album cover on the left with a scrollable clickable tracklist directly on the right.
struct MusicArtistDetailView: View {
    @Environment(AppModel.self) private var model
    let artist: Movie

    struct AlbumEntry: Identifiable {
        let album: Movie
        let tracks: [Movie]
        var id: String { album.id }
    }

    @State private var albums: [AlbumEntry] = []
    @State private var looseTracks: [Movie] = []
    @State private var isLoading = true

    private var current: Movie { model.movie(id: artist.id) ?? artist }
    private var allTracks: [Movie] { albums.flatMap(\.tracks) + looseTracks }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                artistHeader

                if isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 48)
                } else if albums.isEmpty && looseTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(EmptyStateText.message(
                            isOffline: model.isServerUnreachable,
                            offline: tr("Offline: this artist's albums have not been saved on this Mac."),
                            online: tr("No albums or tracks found for this artist.")))
                            .foregroundStyle(Theme.Colors.textSecondary)
                        Button("Try again") { Task { await loadDiscography() } }
                    }
                    .padding(.top, 20)
                } else {
                    VStack(alignment: .leading, spacing: 32) {
                        ForEach(albums) { entry in
                            AlbumInlineRow(album: entry.album, tracks: entry.tracks)
                        }
                        if !looseTracks.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Divider().overlay(Theme.Colors.hairline)
                                Text("Tracks")
                                    .font(Theme.Typography.section)
                                    .foregroundStyle(Theme.Colors.textPrimary)
                                AudioTrackList(tracks: looseTracks, maxHeight: nil)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.top, 74)
            .padding(.bottom, 64)
            .musicMiniBarBottomClearance()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Colors.background.ignoresSafeArea())
        .background(alignment: .top) { CinemaAmbientTopWash() }
        .task(id: artist.id) { await loadDiscography() }
    }

    private var artistHeader: some View {
        HStack(alignment: .center, spacing: 24) {
            AsyncArtwork(
                url: model.imageURL(current, .primary, height: 400),
                blurHash: model.blurHash(for: current),
                targetBlurHashSize: CGSize(width: 32, height: 32),
                contentMode: .fill
            ) {
                Circle()
                    .fill(Theme.Colors.surface)
                    .overlay(
                        Image(systemName: "music.mic")
                            .font(.system(size: 32))
                            .foregroundStyle(Theme.Colors.textTertiary)
                    )
            }
            .artworkAlignment(.top)
            .frame(width: 96, height: 96)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Theme.Colors.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 14, y: 6)

            VStack(alignment: .leading, spacing: 6) {
                Text(current.name)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(2)

                if !isLoading {
                    Text(artistSummaryLine)
                        .font(.subheadline)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }

                if let overview = current.cleanOverview {
                    ExpandableOverview(text: overview, lineLimit: 2, maxWidth: 640)
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 16)

            if !allTracks.isEmpty {
                HStack(spacing: 12) {
                    PlayButton(title: tr("Play")) {
                        model.playAudioQueue(allTracks, startingAt: 0, shuffle: false)
                    }
                    DetailCircleButton(
                        systemName: "shuffle",
                        caption: tr("Shuffle"),
                        help: tr("Shuffle all tracks")
                    ) {
                        model.playAudioQueue(allTracks, startingAt: 0, shuffle: true)
                    }
                    DetailCircleButton(
                        systemName: "wand.and.stars",
                        caption: tr("Mix"),
                        help: tr("Songs that go well with this artist, chosen by the server")
                    ) {
                        model.playInstantMix(from: current)
                    }
                    .disabled(model.isServerUnreachable)
                }
            }
        }
    }

    private var artistSummaryLine: String {
        var parts: [String] = []
        if !albums.isEmpty {
            parts.append(albums.count == 1 ? tr("1 album") : tr("\(albums.count) albums"))
        }
        let count = allTracks.count
        if count > 0 {
            parts.append(count == 1 ? tr("1 track") : tr("\(count) tracks"))
        }
        parts.append(contentsOf: current.genres.prefix(2))
        return parts.joined(separator: " · ")
    }

    private func loadDiscography() async {
        isLoading = true
        let children = await model.children(of: artist.id, sortBy: "PremiereDate,ProductionYear,SortName")
        let albumContainers = children.filter(\.isContainer)
        let directTracks = children.filter(\.isAudio)

        // Sort newest albums first while keeping albums without a year at the end alphabetically.
        let orderedAlbums = albumContainers.sorted { lhs, rhs in
            let ly = lhs.productionYear ?? 0
            let ry = rhs.productionYear ?? 0
            if ly != ry { return ly > ry }
            return lhs.effectiveSortName.localizedStandardCompare(rhs.effectiveSortName) == .orderedAscending
        }

        let loaded = await orderedAlbums.concurrentMap(limit: 6) { album in
            let tracks = await model.children(of: album.id, sortBy: "ParentIndexNumber,IndexNumber,SortName")
            return AlbumEntry(album: album, tracks: tracks.filter(\.isAudio))
        }

        albums = loaded
        looseTracks = directTracks
        if current.imageTag(.primary) == nil {
            model.registerFallbackArtwork(for: current.id, from: orderedAlbums + directTracks)
        }
        isLoading = false
    }
}

/// Proposal 1 single album row: square cover + metadata on the left, scrollable tracklist directly on the right.
struct AlbumInlineRow: View {
    @Environment(AppModel.self) private var model
    let album: Movie
    let tracks: [Movie]
    @State private var isCoverHovered = false

    private var totalDurationText: String? {
        AudioDurationFormatter.totalDuration(of: tracks)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().overlay(Theme.Colors.hairline)
                .padding(.bottom, 22)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 28) {
                    albumCoverColumn.frame(width: 184)
                    tracklistColumn.frame(minWidth: 360)
                }
                VStack(alignment: .leading, spacing: 18) {
                    albumCoverColumn.frame(width: 184)
                    tracklistColumn
                }
            }
        }
    }

    private var albumCoverColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                if !tracks.isEmpty {
                    model.playAudioQueue(tracks, startingAt: 0)
                } else {
                    model.play(album)
                }
            } label: {
                ZStack {
                    Color.clear
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            AsyncArtwork(
                                url: model.imageURL(album, .primary, height: 500),
                                blurHash: album.primaryBlurHash,
                                targetBlurHashSize: CGSize(width: 32, height: 32),
                                contentMode: .fill
                            ) {
                                Theme.Colors.surface.overlay(
                                    Image(systemName: "music.note")
                                        .font(.system(size: 40))
                                        .foregroundStyle(Theme.Colors.textTertiary)
                                )
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                                .strokeBorder(
                                    isCoverHovered ? Theme.Colors.accent.opacity(0.72) : Theme.Colors.hairline,
                                    lineWidth: isCoverHovered ? 1.5 : 0.7
                                )
                        )
                        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
                }
                .overlay(alignment: .bottomTrailing) {
                    if isCoverHovered {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.black)
                            .offset(x: 1)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.white.opacity(0.96)))
                            .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
                            .padding(10)
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .scaleEffect(isCoverHovered ? 1.02 : 1)
                .animation(Theme.Motion.hover, value: isCoverHovered)
            }
            .buttonStyle(.plain)
            .onHover { isCoverHovered = $0 }
            .help("Play \(album.name)")

            VStack(alignment: .leading, spacing: 3) {
                Text(album.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(2)

                let metaParts = [
                    album.productionYear.map(String.init),
                    tracks.isEmpty ? nil : (tracks.count == 1 ? tr("1 track") : tr("\(tracks.count) tracks")),
                    totalDurationText
                ].compactMap { $0 }
                if !metaParts.isEmpty {
                    Text(metaParts.joined(separator: " · "))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private var tracklistColumn: some View {
        if tracks.isEmpty {
            Text("No tracks in this album.")
                .font(.subheadline)
                .foregroundStyle(Theme.Colors.textSecondary)
                .padding(.top, 12)
        } else {
            AudioTrackList(tracks: tracks, maxHeight: tracks.count > 7 ? 276 : nil)
        }
    }
}

/// Dedicated album detail page (when opened directly from Home "Recently added" or Search).
struct MusicAlbumDetailView: View {
    @Environment(AppModel.self) private var model
    let album: Movie

    @State private var tracks: [Movie] = []
    @State private var isLoading = true

    private var current: Movie { model.movie(id: album.id) ?? album }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 36) {
                        coverColumn.frame(width: 220)
                        tracksColumn.frame(minWidth: 380)
                    }
                    VStack(alignment: .leading, spacing: 24) {
                        coverColumn.frame(width: 220)
                        tracksColumn
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.top, 74)
            .padding(.bottom, 64)
            .musicMiniBarBottomClearance()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Colors.background.ignoresSafeArea())
        .background(alignment: .top) { CinemaAmbientTopWash() }
        .task(id: album.id) { await loadTracks() }
    }

    private var coverColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    AsyncArtwork(
                        url: model.imageURL(current, .primary, height: 600),
                        blurHash: current.primaryBlurHash,
                        targetBlurHashSize: CGSize(width: 32, height: 32),
                        contentMode: .fill
                    ) {
                        Theme.Colors.surface.overlay(
                            Image(systemName: "music.note")
                                .font(.system(size: 52))
                                .foregroundStyle(Theme.Colors.textTertiary)
                        )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                        .strokeBorder(Theme.Colors.hairline, lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(0.32), radius: 18, y: 8)

            VStack(alignment: .leading, spacing: 4) {
                Text(current.name)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(3)

                let metaParts = [
                    current.productionYear.map(String.init),
                    tracks.isEmpty ? nil : (tracks.count == 1 ? tr("1 track") : tr("\(tracks.count) tracks")),
                    AudioDurationFormatter.totalDuration(of: tracks)
                ].compactMap { $0 }
                if !metaParts.isEmpty {
                    Text(metaParts.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }

            if !tracks.isEmpty {
                HStack(spacing: 12) {
                    PlayButton(title: tr("Play")) {
                        model.playAudioQueue(tracks, startingAt: 0)
                    }
                    DetailCircleButton(
                        systemName: "shuffle",
                        help: tr("Shuffle album")
                    ) {
                        model.playAudioQueue(tracks, startingAt: 0, shuffle: true)
                    }
                    DetailCircleButton(
                        systemName: "wand.and.stars",
                        help: tr("Songs that go well with this album, chosen by the server")
                    ) {
                        model.playInstantMix(from: current)
                    }
                    .disabled(model.isServerUnreachable)
                }
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private var tracksColumn: some View {
        if isLoading {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 48)
        } else if tracks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(EmptyStateText.message(
                    isOffline: model.isServerUnreachable,
                    offline: tr("Offline: the tracks of this album have not been saved on this Mac."),
                    online: tr("This album contains no tracks.")))
                    .foregroundStyle(Theme.Colors.textSecondary)
                Button("Try again") { Task { await loadTracks() } }
            }
            .padding(.top, 20)
        } else {
            AudioTrackList(tracks: tracks, maxHeight: nil)
        }
    }

    private func loadTracks() async {
        isLoading = true
        let items = await model.children(of: album.id, sortBy: "ParentIndexNumber,IndexNumber,SortName")
        tracks = items.filter(\.isAudio)
        isLoading = false
    }
}

/// Reusable scrollable list of clickable audio tracks / audiobook parts.
struct AudioTrackList: View {
    @Environment(AppModel.self) private var model
    let tracks: [Movie]
    var maxHeight: CGFloat? = 276
    var showProgress = false

    var body: some View {
        let content = LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                AudioTrackRow(
                    track: track,
                    displayIndex: track.indexNumber.map(Int.init) ?? (index + 1),
                    showProgress: showProgress,
                    onPlay: { model.playAudioQueue(tracks, startingAt: index) }
                )
            }
        }
        if let maxHeight {
            ScrollView { content.padding(.trailing, 4) }
                .frame(maxHeight: maxHeight)
        } else {
            content
        }
    }
}

/// Single interactive song or audiobook-part row: track number (Play icon on hover), title, optional progress, and duration.
struct AudioTrackRow: View {
    @Environment(AppModel.self) private var model
    let track: Movie
    let displayIndex: Int
    var showProgress = false
    let onPlay: () -> Void

    @State private var isHovered = false

    private var current: Movie { model.movie(id: track.id) ?? track }
    private var isPlaying: Bool {
        model.musicPlayback?.movie.id == current.id || model.playback?.movie.id == current.id
    }

    var body: some View {
        Button(action: onPlay) {
            HStack(spacing: 12) {
                Group {
                    if isPlaying {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.Colors.accent)
                    } else if isHovered {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                    } else {
                        Text("\(displayIndex)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }
                }
                .frame(width: 24, alignment: .center)

                VStack(alignment: .leading, spacing: 3) {
                    Text(current.name)
                        .font(.system(size: 13.5, weight: isPlaying ? .semibold : .regular))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                    if showProgress, let fraction = current.playbackFraction, current.resumeSeconds > 0 {
                        ProgressBar(fraction: fraction).frame(maxWidth: 160)
                    }
                }

                Spacer(minLength: 12)

                if showProgress && current.isWatched {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }

                if model.downloads.downloadedIds.contains(current.id) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.Colors.textTertiary)
                }

                if let dur = AudioDurationFormatter.trackClock(current.runTimeTicks) {
                    Text(dur)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isPlaying ? Theme.Colors.surfaceHover : (isHovered ? Theme.Colors.surface : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Play", systemImage: "play.fill", action: onPlay)
            InstantMixMenuItem(item: current)
            AddToListMenuItem(movie: current)
            if current.isDirectlyPlayable, model.downloads.canDownload {
                if model.downloads.downloadedIds.contains(current.id) {
                    Button("Delete download", systemImage: "trash") { model.downloads.remove(current.id) }
                } else if !model.downloads.listedIds.contains(current.id) {
                    Button("Download", systemImage: "arrow.down.circle") { model.downloads.download([current]) }
                }
            }
            Divider()
            RouteLink(tr("Details"), value: Route.movie(current.id))
        }
    }
}

/// Shared duration helpers for music albums and multi-part audiobooks.
enum AudioDurationFormatter {
    /// Formats a track's ticks as `m:ss` or `h:mm:ss`.
    static func trackClock(_ ticks: Int64?) -> String? {
        guard let ticks, ticks > 0 else { return nil }
        return formatPlayerTime(Double(ticks) / ticksPerSecond)
    }

    /// Formats the combined duration of a list of tracks as `"44 min"` or `"18 hr 25 min"`.
    static func totalDuration(of items: [Movie]) -> String? {
        let totalTicks = items.compactMap(\.runTimeTicks).reduce(0, +)
        guard totalTicks > 0 else { return nil }
        let minutes = Int((Double(totalTicks) / ticksPerSecond / 60.0).rounded())
        return Movie.durationText(minutes: max(1, minutes))
    }
}
