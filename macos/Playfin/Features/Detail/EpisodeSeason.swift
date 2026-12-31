import SwiftUI

/// Under an episode, the whole season. The row opens on the next one: the former ones are on its left.
struct EpisodeSeasonSection: View {
    let episode: Movie
    let episodes: [Movie]

    var body: some View {
        let start = SeasonStart.index(after: episode.id, in: episodes)
        Shelf(title: SeasonStart.hasNext(after: episode.id, in: episodes) ? tr("Next episodes") : tr("Episodes of the season"),
              titleColor: Theme.Colors.textPrimary, isLazy: true, startCard: (start, EpisodeRowCard.width + Shelf<EmptyView>.spacing, episodes.count)) {
            ForEach(episodes, id: \.id) { EpisodeRowCard(episode: $0, isCurrent: $0.id == episode.id, isSuggestion: true) }
        }
        // The copy on this Mac may be older than the episode: the row starts again once the place is known.
        .id(start)
        .padding(.horizontal, -Theme.Spacing.screenMargin)
        .padding(.top, 10)
    }
}

extension AppModel {
    /// The season of an episode: the copy on this Mac first, then the server. Asked by the page, not by the row: SwiftUI
    /// never starts the task of a view that has nothing to show yet.
    func loadSeason(of episode: Movie, _ show: ([Movie]) -> Void) async {
        guard episode.itemType == "Episode", let seriesId = episode.seriesId, let seasonId = episode.seasonId else { return }
        let cached = await cachedEpisodes(for: seriesId, seasonId: seasonId)
        guard !Task.isCancelled else { return }
        if !cached.isEmpty { show(cached) }
        let fresh = await episodes(for: seriesId, seasonId: seasonId)
        guard !Task.isCancelled, !fresh.isEmpty else { return }
        show(fresh)
    }
}

/// Where the season of an episode starts (pure functions, tested).
enum SeasonStart {
    static func hasNext(after id: String, in episodes: [Movie]) -> Bool {
        episodes.firstIndex { $0.id == id }.map { $0 + 1 < episodes.count } ?? false
    }

    /// The next one. For the last one, itself: there is nothing after it.
    static func index(after id: String, in episodes: [Movie]) -> Int {
        guard let place = episodes.firstIndex(where: { $0.id == id }) else { return 0 }
        return min(place + 1, episodes.count - 1)
    }
}
