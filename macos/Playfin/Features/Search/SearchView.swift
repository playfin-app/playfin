import SwiftUI

/// A group of results (Movies, Series, Audiobooks…).
struct SearchSection: Identifiable {
    let title: String
    let items: [Movie]
    var id: String { title }
}

/// Sorts a search's results by type, in a fixed order (pure function, tested).
enum SearchGrouping {
    static func sections(from items: [Movie]) -> [SearchSection] {
        let groups: [(title: String, types: [String])] = [
            ("Movies", ["Movie"]), ("Series", ["Series"]), ("Episodes", ["Episode"]),
            ("Audiobooks", ["AudioBook"]), ("Books", ["Book"]),
            ("Music", ["Audio", "MusicAlbum", "MusicArtist"]), ("Collections", ["BoxSet"])
        ]
        var used = Set<String>()
        var result: [SearchSection] = []
        for group in groups {
            let matching = items.filter { item in
                group.types.contains { item.itemType?.caseInsensitiveCompare($0) == .orderedSame }
            }
            matching.forEach { used.insert($0.id) }
            if !matching.isEmpty { result.append(SearchSection(title: group.title, items: matching)) }
        }
        let others = items.filter { !used.contains($0.id) }
        if !others.isEmpty { result.append(SearchSection(title: "Other", items: others)) }
        return result
    }
}

/// Search screen: queries the server across all libraries (movies, series, episodes, audiobooks,
/// music, collections). Without a server, falls back to the movies already saved.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @FocusState private var fieldFocused: Bool

    @State private var sections: [SearchSection] = []
    @State private var isSearching = false
    @State private var isLocalFallback = false
    @State private var searchError: String?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            if trimmedQuery.isEmpty {
                explorationView
            } else if let searchError {
                ContentUnavailableView {
                    Label("Search failed", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(searchError)
                } actions: {
                    Button("Try again") { Task { await runSearch(trimmedQuery) } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sections.isEmpty && !isSearching {
                ContentUnavailableView.search(text: query)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                resultsView
            }
        }
        .background(Theme.Colors.background)
        .background(alignment: .top) { CinemaAmbientTopWash() }
        .task { await model.loadMoviesIfNeeded() }
        .task(id: trimmedQuery) {
            let key = trimmedQuery
            guard !key.isEmpty else {
                sections = []; searchError = nil; isSearching = false
                return
            }
            // Short delay: not one request per typed letter. `task(id:)` cancels the previous search.
            // The indicator shows as soon as typing starts (no "No results" while waiting).
            isSearching = true
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await runSearch(key)
        }
    }

    private func runSearch(_ key: String) async {
        isSearching = true
        let outcome = await model.search(key)
        guard !Task.isCancelled, key == trimmedQuery else { return }
        isSearching = false
        switch outcome {
        case .results(let items):
            sections = SearchGrouping.sections(from: items); isLocalFallback = false; searchError = nil
        case .localOnly(let items):
            sections = SearchGrouping.sections(from: items); isLocalFallback = true; searchError = nil
        case .failed(let message):
            sections = []; searchError = message
        }
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.Colors.textSecondary)
            TextField("Search your library…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Theme.Colors.textPrimary)
                .focused($fieldFocused)
                // ⌘F / ⌘K or click on "Search": one can type right away.
                .onAppear { fieldFocused = true }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Clear the search")
                .accessibilityLabel("Clear the search")
            }
            if isSearching || model.isLoadingMovies {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .frame(maxWidth: 540)
        .background(CinemaGlassCapsule(borderOpacity: 0.28, shadowRadius: 18))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, Theme.Spacing.searchBarTopInset)
        .padding(.bottom, 26)
    }

    private var explorationView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !model.latestByLibrary.isEmpty {
                    ForEach(model.latestByLibrary, id: \.library.id) { row in
                        let ratio = Movie.commonCardAspectRatio(of: row.items)
                        let isMusic = row.library.collectionType?.lowercased() == "music"
                        Shelf(title: "Recently added in \(row.library.name)", cardWidth: Theme.Layout.posterWidth) {
                            ForEach(row.items, id: \.id) { movie in
                                RouteLink(value: Route.browse(movie, inMusicLibrary: isMusic)) {
                                    ShelfCard(base: Theme.Layout.posterWidth) {
                                        PosterCard(movie: movie, aspectRatio: ratio).frame(width: $0)
                                    }
                                }
                                .buttonStyle(CardButtonStyle())
                            }
                        }
                    }
                } else if !model.latest.isEmpty {
                    let recentItems = Array(model.latest.prefix(12))
                    let ratio = Movie.commonCardAspectRatio(of: recentItems)
                    Shelf(title: "Recently added", cardWidth: Theme.Layout.posterWidth) {
                        ForEach(recentItems, id: \.id) { movie in
                            RouteLink(value: Route.movie(movie.seriesPageId)) {
                                ShelfCard(base: Theme.Layout.posterWidth) {
                                    PosterCard(movie: movie, aspectRatio: ratio).frame(width: $0)
                                }
                            }
                            .buttonStyle(CardButtonStyle())
                        }
                    }
                }
            }
            .padding(.vertical, Theme.Spacing.lg)
            .musicMiniBarBottomClearance()
        }
    }

    private var resultsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if isLocalFallback {
                    Label("Server unreachable: results limited to items saved on this Mac.", systemImage: "wifi.slash")
                        .font(.callout).foregroundStyle(Theme.Colors.warning)
                }
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 14) {
                        Text("\(section.title) (\(section.items.count))").font(.title2.bold())
                        if section.title == "Episodes" {
                            ForEach(section.items, id: \.id) { episode in
                                RouteLink(value: Route.movie(episode.id)) {
                                    OverviewResultRow(movie: episode, highlight: trimmedQuery)
                                }
                                .buttonStyle(CardButtonStyle())
                            }
                        } else {
                            let ratio = Movie.commonCardAspectRatio(of: section.items)
                            // Fixed width: a card keeps the same size whether there are one or twenty results.
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: Theme.Layout.posterWidth, maximum: Theme.Layout.posterWidth), spacing: 20)],
                                alignment: .leading, spacing: 24
                            ) {
                                ForEach(section.items, id: \.id) { item in
                                    RouteLink(value: searchRoute(for: item)) {
                                        PosterCard(movie: item, aspectRatio: ratio)
                                    }
                                    .buttonStyle(CardButtonStyle())
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.vertical, Theme.Spacing.lg)
            .musicMiniBarBottomClearance()
        }
    }
}

extension SearchView {
    /// A song or an album opens its artist's page; everything else its own page.
    func searchRoute(for item: Movie) -> Route {
        item.opensArtistPage ? .artist(ofItem: item.id) : .movie(item.id)
    }
}

/// Local search in the list of saved movies (offline fallback; pure functions, tested).
enum MovieSearch {
    static func genres(in movies: [Movie]) -> [String] {
        Set(movies.flatMap(\.genres)).sorted()
    }

    static func titleMatches(in movies: [Movie], query: String) -> [Movie] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return movies.filter {
            $0.name.localizedStandardContains(query) || $0.genres.contains { g in g.localizedStandardContains(query) }
                || ($0.overview?.localizedStandardContains(query) ?? false)
        }
    }
}

/// Horizontal card for a result found in the synopsis.
struct OverviewResultRow: View {
    @Environment(AppModel.self) private var model
    let movie: Movie
    let highlight: String
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 16) {
            AsyncArtwork(
                url: model.imageURL(movie, .primary, height: 180),
                blurHash: movie.primaryBlurHash,
                contentMode: .fill
            )
            .frame(width: 60, height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 4) {
                Text(movie.name)
                    .font(.headline)

                Text(movie.infoLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let overview = movie.cleanOverview {
                    Text(overview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isHovered ? Theme.Colors.surface : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}
