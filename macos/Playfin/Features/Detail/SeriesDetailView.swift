import SwiftUI

/// Detail page of a TV series (PlxNative / Plex style).
/// Shows the hero banner, the series metadata, the season picker
/// and the full list of episodes with thumbnails, durations, synopses and direct play.
struct SeriesDetailView: View {
    @Environment(AppModel.self) private var model
    let series: Movie

    /// Audio and subtitles chosen before starting playback (for the episode that will be played).
    @State private var trackSelection = DetailTrackSelection()
    @State private var related = RelatedContent()
    /// Files of the episode that will be played, and the one chosen on this page.
    @State private var versions: [MediaVersion] = []
    @State private var versionId: String?
    @State private var seasonsList: [Movie] = []
    @State private var selectedSeasonId: String? = nil
    @State private var episodesList: [Movie] = []
    @State private var isLoadingSeasons = false
    /// The server has answered for the seasons (a series without any season shows its empty message).
    @State private var seasonsLoaded = false
    @State private var isLoadingEpisodes = false
    /// Season whose episodes are displayed (differs from `selectedSeasonId` while another season is loading).
    @State private var shownSeasonId: String?
    @State private var canDelete = false

    private var currentSeries: Movie {
        model.movie(id: series.id) ?? series
    }

    /// Episode to play, like Plex: the one in progress or "up next" for the series (all seasons combined),
    /// otherwise the first unwatched of the displayed season.
    private var nextEpisode: Movie? {
        if let upcoming = (model.resume + model.nextUp).first(where: { $0.seriesId == series.id }) {
            return model.movie(id: upcoming.id) ?? upcoming
        }
        return currentEpisodes.first(where: { !$0.isWatched }) ?? currentEpisodes.first
    }

    /// The episodes shown, with what changed since they were loaded (one marked as watched…).
    private var currentEpisodes: [Movie] { episodesList.map { model.movie(id: $0.id) ?? $0 } }

    /// Episode shown first in the row: the one to watch (in progress or next), otherwise the first unwatched
    /// of the season; a season fully watched starts at its first episode.
    private var startEpisodeIndex: Int {
        if let next = nextEpisode, let index = episodesList.firstIndex(where: { $0.id == next.id }) { return index }
        return currentEpisodes.firstIndex(where: { !$0.isWatched }) ?? 0
    }

    /// Season to open: that of the next episode, otherwise the first real season (not "Specials").
    private func preferredSeasonId(in seasons: [Movie]) -> String? {
        if let seasonId = (model.resume + model.nextUp).first(where: { $0.seriesId == series.id })?.seasonId,
           seasons.contains(where: { $0.id == seasonId }) {
            return seasonId
        }
        return (seasons.first { ($0.indexNumber ?? 0) > 0 } ?? seasons.first)?.id
    }

    /// "Season 1 · 10 episodes" (a single title above the episodes).
    private var episodesTitle: String {
        let name = selectedSeason?.name ?? tr("Episodes")
        guard !episodesList.isEmpty else { return name }
        return "\(name) · " + (episodesList.count > 1 ? tr("\(episodesList.count) episodes") : tr("1 episode"))
    }

    private var selectedSeason: Movie? {
        seasonsList.first { $0.id == selectedSeasonId } ?? seasonsList.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DetailTopSpace()

                MovieLogoOrTitle(movie: currentSeries)
                    .frame(maxWidth: 580, alignment: .leading)

                // Single serene metadata line: Year · Seasons · Genre · Resolution · ★ Score.
                metadataRow

                if let overview = currentSeries.cleanOverview {
                    ExpandableOverview(text: overview, lineLimit: 3, maxWidth: 600)
                }

                // Buttons on the left; Starring cleanly right-aligned at the same baseline.
                HStack(alignment: .bottom, spacing: 24) {
                    buttons
                    Spacer(minLength: 24)
                    DetailCredits(item: currentSeries)
                }
                .padding(.top, 6)

                // A single season: no picker, its name is shown above the episodes.
                if seasonsList.count > 1 { seasonPicker }
                episodesSection

                AfterPageChange {
                    CastCrewSection(movie: currentSeries)
                        .padding(.top, 8)
                    RelatedSections(content: related)
                    DetailAboutSection(item: currentSeries, fileItemId: nextEpisode?.id, versionId: versionId)
                }

                Spacer().frame(height: 60)
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .musicMiniBarBottomClearance()
        }
        .background {
            DetailBackdrop(item: currentSeries)
        }
        .task { canDelete = await model.canDelete(series.id) }
        .onChange(of: model.deletedIds) { _, ids in
            related.similar.removeAll { ids.contains($0.id) }
            guard episodesList.contains(where: { ids.contains($0.id) }) else { return }
            episodesList.removeAll { ids.contains($0.id) }
            // The last episode takes its season with it.
            Task { await loadSeasons() }
        }
        .task {
            await model.loadDetails(of: series.id)
            await loadSeasons()
        }
        .task {
            let content = await model.relatedContent(for: series)
            withAnimation(Theme.Motion.fade) { related = content }
        }
        // Another episode to play has its own files.
        .task(id: nextEpisode?.id) {
            versionId = nil
            versions = []
            guard let id = nextEpisode?.id else { return }
            let files = await model.mediaVersions(for: id)
            guard !Task.isCancelled else { return }
            withAnimation(Theme.Motion.fade) { versions = files }
        }
        // `task(id:)` cancels the request of the old season when another one is chosen.
        .task(id: selectedSeasonId) {
            if let id = selectedSeasonId {
                await loadEpisodes(seasonId: id)
            }
        }
        // Space plays the next episode from anywhere on the page.
        .onKeyPress(.space) {
            guard let ep = nextEpisode else { return .ignored }
            play(ep, fromStart: false)
            return .handled
        }
    }

    /// "2024 · 2 Seasons · Drama · 4K UHD": clean single metadata line.
    private var metadataParts: [String] {
        var parts: [String] = []
        if let year = currentSeries.productionYear { parts.append(String(year)) }
        if !seasonsList.isEmpty {
            parts.append(seasonsList.count > 1 ? tr("\(seasonsList.count) Seasons") : tr("1 Season"))
        }
        if let genre = currentSeries.genres.first { parts.append(genre) }
        if let badge = nextEpisode?.resolutionBadge { parts.append(badge) }
        return parts
    }

    private var metadataRow: some View {
        HStack(spacing: 8) {
            ForEach(Array(metadataParts.enumerated()), id: \.offset) { index, part in
                if index > 0 { Text("·").foregroundStyle(Theme.Colors.textTertiary) }
                Text(part).foregroundStyle(Theme.Colors.textSecondary)
            }
            if let score = currentSeries.communityRating, score > 0 {
                if !metadataParts.isEmpty { Text("·").foregroundStyle(Theme.Colors.textTertiary) }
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
            if let nextEp = nextEpisode {
                PlayButton(title: nextEp.playButtonTitle) { play(nextEp, fromStart: false) }
                    .keyboardShortcut(.defaultAction) // Return plays

                TrailerButton(trailer: related.trailer)

                if nextEp.resumeSeconds > 0 {
                    DetailCircleButton(systemName: "arrow.counterclockwise", caption: tr("Restart"), help: tr("Play from the beginning")) {
                        play(nextEp, fromStart: true)
                    }
                }

                DetailTrackButtons(itemId: nextEp.id, versionId: versionId, selection: $trackSelection)
            } else {
                TrailerButton(trailer: related.trailer)
            }

            DownloadButton(item: currentSeries, seasonId: selectedSeasonId)

            DetailCircleButton(
                systemName: currentSeries.isWatched ? "checkmark.circle.fill" : "checkmark",
                tint: currentSeries.isWatched ? Theme.Colors.watched : .white,
                caption: tr("Watched"),
                help: currentSeries.isWatched ? tr("Mark the series as unwatched") : tr("Mark the series as watched"),
                action: toggleWatched
            )

            DetailCircleButton(
                systemName: currentSeries.isFavorite ? "heart.fill" : "heart",
                tint: currentSeries.isFavorite ? Theme.Colors.favorite : .white,
                caption: tr("Favourite"),
                help: currentSeries.isFavorite ? tr("Remove from favourites") : tr("Add to favourites"),
                action: toggleFavorite
            )

            AddToListButton(item: currentSeries)
            // Last: it only exists for some episodes, and arrives a moment after the others.
            if let nextEp = nextEpisode {
                DetailVersionButton(itemId: nextEp.id, versions: versions, selection: $versionId)
            }
            if canDelete { DeleteFromServerButton(item: currentSeries) }
        }
        .fixedSize()
    }

    /// Clean Cinema Pure season selector pills with episode count aligned on the right.
    private var seasonPicker: some View {
        HStack(alignment: .center, spacing: 12) {
            FlowLayout(spacing: 10) {
                ForEach(seasonsList, id: \.id) { season in
                    let isSelected = selectedSeason?.id == season.id
                    Button { select(season) } label: {
                        Text(season.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background {
                                if isSelected {
                                    Capsule().fill(Theme.Colors.accent)
                                } else {
                                    Capsule()
                                        .fill(Theme.Colors.surface)
                                        .overlay(Capsule().strokeBorder(Theme.Colors.hairline, lineWidth: 0.8))
                                }
                            }
                            .foregroundStyle(isSelected ? Theme.Colors.accentForeground : Theme.Colors.textPrimary)
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            Spacer(minLength: 12)
            if !episodesList.isEmpty {
                Text(episodesList.count > 1 ? "\(episodesList.count) episodes" : "1 episode")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize()
            }
        }
        .padding(.top, 10)
    }

    /// Episodes of the selected season.
    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch EpisodesSectionState.state(
                selectedSeasonId: selectedSeasonId, shownSeasonId: shownSeasonId, isLoadingEpisodes: isLoadingEpisodes,
                seasonsLoaded: seasonsLoaded, hasSeasons: !seasonsList.isEmpty, hasEpisodes: !episodesList.isEmpty
            ) {
            case .loading:
                // Seasons or episodes not known yet: never "No episode" for a moment before they arrive.
                ProgressView().frame(maxWidth: .infinity).frame(height: 200)
            case .empty:
                VStack(alignment: .leading, spacing: 8) {
                    Text(EmptyStateText.message(
                        isOffline: model.isServerUnreachable,
                        offline: tr("Offline: the episodes of this season have not been saved on this Mac."),
                        online: tr("No episode available for this season.")))
                        .foregroundStyle(Theme.Colors.textSecondary)
                    Button("Try again") {
                        if let id = selectedSeasonId {
                            Task { await loadEpisodes(seasonId: id) }
                        } else {
                            Task { await loadSeasons() }
                        }
                    }
                }
                .padding(.vertical, 16)
            case .episodes:
                // When the season picker is visible above, omit the duplicate title row.
                Shelf(title: seasonsList.count > 1 ? nil : episodesTitle, titleColor: .white, isLazy: true,
                      startCard: (startEpisodeIndex, EpisodeRowCard.width + Shelf<EmptyView>.spacing, episodesList.count)) {
                    ForEach(episodesList, id: \.id) { episode in
                        EpisodeRowCard(episode: episode)
                    }
                }
                .padding(.horizontal, -Theme.Spacing.screenMargin)
                .id(shownSeasonId)
                .transition(.opacity)
            }
        }
        .padding(.top, 8)
    }

    private func select(_ season: Movie) {
        withAnimation(Theme.Motion.standard) { selectedSeasonId = season.id }
    }

    private func play(_ episode: Movie, fromStart: Bool) {
        model.play(episode, fromStart: fromStart, tracks: trackSelection.forPlayback, version: versionId)
    }

    private func toggleWatched() { Task { await model.toggleWatched(currentSeries) } }
    private func toggleFavorite() { Task { await model.toggleFavorite(currentSeries) } }

    private func loadSeasons() async {
        // The known seasons show right away, the server updates afterwards.
        let cached = await model.cachedSeasons(for: series.id)
        if !cached.isEmpty, seasonsList.isEmpty {
            seasonsList = cached
            if selectedSeasonId == nil { selectedSeasonId = preferredSeasonId(in: cached) }
        }
        isLoadingSeasons = cached.isEmpty
        let list = await model.seasons(for: series.id)
        guard !Task.isCancelled else { return }
        isLoadingSeasons = false
        seasonsLoaded = true
        guard !list.isEmpty else { return }
        seasonsList = list
        if selectedSeasonId == nil || !list.contains(where: { $0.id == selectedSeasonId }) {
            selectedSeasonId = preferredSeasonId(in: list)
        }
    }

    private func loadEpisodes(seasonId: String) async {
        let cached = await model.cachedEpisodes(for: series.id, seasonId: seasonId)
        guard !Task.isCancelled else { return }
        if !cached.isEmpty { show(cached, of: seasonId) }
        isLoadingEpisodes = cached.isEmpty
        let list = await model.episodes(for: series.id, seasonId: seasonId)
        // A response from an abandoned season must not replace the episodes of the displayed season.
        guard !Task.isCancelled, selectedSeasonId == seasonId else { return }
        isLoadingEpisodes = false
        if !list.isEmpty || cached.isEmpty { show(list, of: seasonId) }
    }

    private func show(_ episodes: [Movie], of seasonId: String) {
        withAnimation(Theme.Motion.standard) {
            episodesList = episodes
            shownSeasonId = seasonId
        }
    }
}

/// What the episodes area of a series page shows (pure function, tested).
enum EpisodesSectionState: Equatable {
    case loading, empty, episodes

    static func state(
        selectedSeasonId: String?, shownSeasonId: String?, isLoadingEpisodes: Bool,
        seasonsLoaded: Bool, hasSeasons: Bool, hasEpisodes: Bool
    ) -> EpisodesSectionState {
        // No season chosen yet: the seasons are loading, unless the server said there are none.
        guard selectedSeasonId != nil else { return seasonsLoaded && !hasSeasons ? .empty : .loading }
        // Another season is loading: not the episodes of the old one under the new title.
        guard shownSeasonId == selectedSeasonId else { return .loading }
        if hasEpisodes { return .episodes }
        return isLoadingEpisodes ? .loading : .empty
    }
}

/// Card of an episode. As everywhere else: a click opens its page, and the button on its picture plays it.
struct EpisodeRowCard: View {
    @Environment(AppModel.self) private var model
    let episode: Movie
    /// The one whose page is open.
    var isCurrent = false
    /// On the page of another episode: takes its place (see `AppModel.openPage`).
    var isSuggestion = false
    @State private var isHovered = false

    static let width: CGFloat = 300

    private var currentEpisode: Movie {
        model.movie(id: episode.id) ?? episode
    }

    var body: some View {
        RouteLink(value: Route.movie(currentEpisode.id), isSuggestion: isSuggestion) { content }
        .buttonStyle(CardButtonStyle())
        .disabled(isCurrent)
        .opacity(isCurrent ? 0.45 : 1)
        .onHover { isHovered = $0 && !isCurrent }
        .contextMenu {
            Button(currentEpisode.resumeSeconds > 0 ? "Resume" : "Play", systemImage: "play.fill") {
                model.play(currentEpisode, fromStart: false)
            }
            if currentEpisode.resumeSeconds > 0 {
                Button("Play from the beginning", systemImage: "arrow.counterclockwise") {
                    model.play(currentEpisode, fromStart: true)
                }
            }
            WatchedMenuItems(movie: currentEpisode)
            AddToListMenuItem(movie: currentEpisode)
            Divider()
            if model.downloads.downloadedIds.contains(currentEpisode.id) {
                Button("Delete download", systemImage: "trash", role: .destructive) {
                    model.downloads.remove(currentEpisode.id)
                }
            } else if model.downloads.canDownload {
                Button("Download", systemImage: "arrow.down.circle") { model.downloads.download([currentEpisode]) }
            }
            if !isCurrent {
                Divider()
                RouteLink(value: Route.movie(currentEpisode.id), isSuggestion: isSuggestion) { Text("Details") }
            }
        }
        .accessibilityLabel(currentEpisode.episodeSubtitle ?? currentEpisode.name)
        .accessibilityAction(named: Text("Play")) { model.play(currentEpisode, fromStart: false) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        AsyncArtwork(
                            url: model.episodeThumbnailURL(currentEpisode, height: 360),
                            blurHash: currentEpisode.primaryBlurHash,
                            targetBlurHashSize: CGSize(width: 48, height: 27),
                            contentMode: .fill
                        )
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
            .overlay(alignment: .topTrailing) {
                if currentEpisode.userData?.played == true {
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
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if isHovered {
                    PlayOverlayButton(item: currentEpisode, size: 34)
                        .padding(10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .overlay(alignment: .bottom) {
                if let fraction = currentEpisode.playbackFraction {
                    ProgressBar(fraction: fraction)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                }
            }
            .overlay(alignment: .topLeading) { DownloadedBadge(itemId: currentEpisode.id).padding(8) }
            .frame(width: Self.width, height: 169)
            .scaleEffect(isHovered ? 1.025 : 1)

            HStack(spacing: 6) {
                if let index = currentEpisode.indexNumber {
                    Text("E\(index) ·")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                Text(currentEpisode.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let trailing = currentEpisode.remainingText ?? currentEpisode.durationMinutes.flatMap({ $0 > 0 ? "\($0)m" : nil }) {
                    Text(trailing)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(width: Self.width)

            // Always 2 lines tall, even without a summary: every card of the row keeps the same height.
            Text(currentEpisode.cleanOverview ?? "")
                .font(.system(size: 12))
                .foregroundStyle(Theme.Colors.textSecondary)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(width: Self.width, alignment: .leading)
        }
        .contentShape(Rectangle())
        .animation(Theme.Motion.hover, value: isHovered)
    }
}
