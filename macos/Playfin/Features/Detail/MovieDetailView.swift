import SwiftUI

/// Detail page of a movie, faithful to the PlxNative / Plex design.
/// Shows the official clear logo, detailed metadata, multiple ratings (IMDb, Rotten Tomatoes, TMDB),
/// the iconic white Play/Resume button, the director and the cast (Cast & Crew).
struct MovieDetailView: View {
    @Environment(AppModel.self) private var model
    let movie: Movie

    /// Audio and subtitles chosen before starting playback.
    @State private var trackSelection = DetailTrackSelection()
    @State private var related = RelatedContent()
    /// Files of the movie, and the one chosen on this page.
    @State private var versions: [MediaVersion] = []
    @State private var versionId: String?
    /// The other episodes of its season, for an episode.
    @State private var season: [Movie] = []
    @State private var canDelete = false

    private var currentMovie: Movie {
        model.movie(id: movie.id) ?? movie
    }

    private var seriesId: String? {
        guard currentMovie.itemType == "Episode", let id = currentMovie.seriesId, !id.isEmpty else { return nil }
        return id
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DetailTopSpace()

                if let seriesId { seriesLink(seriesId) }

                MovieLogoOrTitle(movie: currentMovie)
                    .frame(maxWidth: 580, alignment: .leading)

                // Single serene metadata line: Year · Duration · Rating · Resolution · ★ Score.
                unifiedMetadataRow

                // Clean concise synopsis (3 lines, expandable if long).
                if let overview = currentMovie.cleanOverview {
                    ExpandableOverview(text: overview, lineLimit: 3, maxWidth: 600)
                }

                // Actions on the left; Directed by / Starring cleanly right-aligned at the same baseline.
                HStack(alignment: .bottom, spacing: 24) {
                    buttons
                    Spacer(minLength: 24)
                    DetailCredits(item: currentMovie)
                }
                .padding(.top, 6)

                AfterPageChange {
                    CastCrewSection(movie: currentMovie)
                        .padding(.top, 12)
                    if season.count > 1 { EpisodeSeasonSection(episode: currentMovie, episodes: season) }
                    RelatedSections(content: related)
                    DetailAboutSection(item: currentMovie, fileItemId: currentMovie.id, versionId: versionId)
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.bottom, 60)
            .musicMiniBarBottomClearance()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Immersive background: the movie image with the PlxNative gradient
        .background {
            DetailBackdrop(item: currentMovie)
        }
        // The cast is not in the lists (to keep them light): we load it here.
        .task { await model.loadDetails(of: movie.id) }
        // Opened from a list that does not give the season: known with the details.
        .task(id: currentMovie.seasonId) {
            await model.loadSeason(of: currentMovie) { episodes in withAnimation(Theme.Motion.fade) { season = episodes } }
        }
        .task { canDelete = await model.canDelete(movie.id) }
        .onChange(of: model.deletedIds) { _, ids in
            season.removeAll { ids.contains($0.id) }
            related.similar.removeAll { ids.contains($0.id) }
        }
        .task {
            let files = await model.mediaVersions(for: movie.id)
            withAnimation(Theme.Motion.fade) { versions = files }
        }
        .task {
            let content = await model.relatedContent(for: movie)
            withAnimation(Theme.Motion.fade) { related = content }
        }
        // Space plays from anywhere on the page.
        .onKeyPress(.space) {
            play(fromStart: false)
            return .handled
        }
    }

    private var unifiedMetadataRow: some View {
        HStack(spacing: 8) {
            let parts = [
                currentMovie.productionYear.map(String.init),
                currentMovie.formattedDuration,
                currentMovie.officialRating.flatMap { $0.isEmpty ? nil : $0 },
                shownVersion.flatMap(VersionText.resolution) ?? currentMovie.resolutionBadge
            ].compactMap { $0 }

            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 { Text("·").foregroundStyle(Theme.Colors.textTertiary) }
                Text(part).foregroundStyle(Theme.Colors.textSecondary)
            }
            if let score = currentMovie.communityRating, score > 0 {
                if !parts.isEmpty { Text("·").foregroundStyle(Theme.Colors.textTertiary) }
                HStack(spacing: 3) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.Colors.textSecondary)
                    Text(String(format: "%.1f", score))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
        }
        .font(.system(size: 14, weight: .medium))
        .lineLimit(1)
    }

    private var buttons: some View {
        HStack(spacing: 14) {
            PlayButton(title: currentMovie.resumeSeconds > 0 ? tr("Resume") : tr("Play")) { play(fromStart: false) }
                .keyboardShortcut(.defaultAction) // Return plays

            // An episode has no trailer of its own.
            if seriesId == nil { TrailerButton(trailer: related.trailer) }

            if currentMovie.resumeSeconds > 0 {
                DetailCircleButton(systemName: "arrow.counterclockwise", caption: tr("Restart"), help: tr("Play from the beginning")) {
                    play(fromStart: true)
                }
            }

            DetailTrackButtons(itemId: currentMovie.id, versionId: versionId, selection: $trackSelection)

            DownloadButton(item: currentMovie, versionId: versionId)

            DetailCircleButton(
                systemName: currentMovie.isWatched ? "checkmark.circle.fill" : "checkmark",
                tint: currentMovie.isWatched ? Theme.Colors.watched : .white,
                caption: tr("Watched"),
                help: currentMovie.isWatched ? tr("Mark as unwatched") : tr("Mark as watched"),
                action: toggleWatched
            )

            DetailCircleButton(
                systemName: currentMovie.isFavorite ? "heart.fill" : "heart",
                tint: currentMovie.isFavorite ? Theme.Colors.favorite : .white,
                caption: tr("Favourite"),
                help: currentMovie.isFavorite ? tr("Remove from favourites") : tr("Add to favourites"),
                action: toggleFavorite
            )

            AddToListButton(item: currentMovie)
            // Last: it only exists for some films, and arrives a moment after the others.
            DetailVersionButton(itemId: currentMovie.id, versions: versions, selection: $versionId)
            if canDelete { DeleteFromServerButton(item: currentMovie) }
        }
        .fixedSize()
    }

    /// Episode: direct link to the page of its series (whatever screen one comes from).
    private func seriesLink(_ seriesId: String) -> some View {
        RouteLink(value: Route.movie(seriesId)) {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.stack")
                Text(currentMovie.seriesName ?? tr("View the series"))
                if let season = currentMovie.seasonName ?? currentMovie.parentIndexNumber.map({ tr("Season \($0)") }) {
                    Text("·").foregroundStyle(Theme.Colors.textTertiary)
                    Text(season)
                }
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(CinemaGlassCapsule(borderOpacity: 0.18, shadowRadius: 8))
        }
        .buttonStyle(PressableButtonStyle())
        .help("Open the series page")
    }

    private func play(fromStart: Bool) {
        model.play(currentMovie, fromStart: fromStart, tracks: trackSelection.forPlayback, version: versionId)
    }

    /// The file that will be played, when the movie has several.
    private var shownVersion: MediaVersion? {
        guard versions.count > 1, let id = model.playedVersion(of: movie.id, chosen: versionId) else { return nil }
        return versions.first { $0.id == id }
    }

    private func toggleWatched() { Task { await model.toggleWatched(currentMovie) } }
    private func toggleFavorite() { Task { await model.toggleFavorite(currentMovie) } }
}

/// Shows the official movie logo (ClearLogo) if it exists in Jellyfin,
/// or gracefully falls back to the title in bold white text with a drop shadow.
struct MovieLogoOrTitle: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let movie: Movie
    /// For an episode, the logo is that of its series.
    var logoOwnerIsSeries = false
    var maxLogoHeight: CGFloat = 130
    var titleFont: Font = Theme.Typography.detail

    /// Logo only if the server has one (otherwise a useless request, then the title jumping).
    private var logoURL: URL? {
        if logoOwnerIsSeries, movie.itemType == "Episode", let seriesId = movie.seriesId, !seriesId.isEmpty,
           let client = model.client {
            return URL(string: client.imageUrl(itemId: seriesId, kind: .logo, maxHeight: 320, tag: nil))
        }
        guard movie.imageTag(.logo) != nil else { return nil }
        return model.imageURL(movie, .logo, height: 320)
    }

    var body: some View {
        if let url = logoURL {
            AsyncArtwork(
                url: url,
                content: { image in
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: maxLogoHeight, alignment: .bottomLeading)
                        .shadow(color: .black.opacity(0.6), radius: 10, x: 0, y: 4)
                },
                placeholder: {
                    // The title in the meantime (and forever if the server has no logo), in a frame of the
                    // same height as the logo: the page does not jump when it arrives.
                    titleFallback
                }
            )
            .artworkAlignment(.bottomLeading)
            .frame(height: maxLogoHeight)
            .accessibilityLabel(movie.displayTitle)
        } else {
            titleFallback
        }
    }

    /// The name of an episode does not tell which one it is: its number comes first, as on the cards of its season.
    private var title: Text {
        guard !logoOwnerIsSeries else { return Text(verbatim: movie.displayTitle) }
        guard let number = movie.episodeNumber else { return Text(verbatim: movie.name) }
        return Text(verbatim: "E\(number) · ").foregroundStyle(Theme.Colors.textSecondary) + Text(verbatim: movie.name)
    }

    private var titleFallback: some View {
        title
            .font(titleFont)
            .foregroundStyle(Theme.Colors.textPrimary)
            .shadow(color: colorScheme == .dark ? .black.opacity(0.7) : .clear, radius: 8, x: 0, y: 3)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .accessibilityLabel(logoOwnerIsSeries ? movie.displayTitle : movie.spokenName)
    }
}
