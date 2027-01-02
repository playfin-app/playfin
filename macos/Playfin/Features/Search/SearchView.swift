import SwiftUI

/// Search screen: what each library has (movies, series, episodes, audiobooks, music…), and apart, what the request server could
/// add to it. Without a server, falls back to the movies already saved.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query: String
    @FocusState private var fieldFocused: Bool
    @State private var results: SearchResults
    @State private var tint: Color?
    /// Times that "Try again" was clicked.
    @State private var attempts = 0

    /// Width of the cards of a grid: as many as possible, widened to fill the row.
    static let columns: (min: CGFloat, max: CGFloat) = (160, 210)

    init(text: String = "", scope: SearchScope = .all) {
        _query = State(initialValue: text)
        let results = SearchResults()
        results.chosen = scope
        _results = State(initialValue: results)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct Attempt: Equatable {
        let text: String
        let number: Int
    }

    /// Searched again after a new sign-in, too.
    private struct Asked: Equatable {
        let text: String
        let server: String?
        let isSignedIn: Bool
    }

    var body: some View {
        let canAdd = model.requests.address != nil
        let scope = results.scope(canAdd: canAdd)
        let toAdd = results.toAdd(model.requests)
        VStack(spacing: 0) {
            searchBar
            if trimmedQuery.isEmpty {
                explorationView
            } else {
                if canAdd || !results.sections.isEmpty {
                    SearchScopeBar(results: results, text: trimmedQuery, scope: scope, toAdd: canAdd ? toAdd.count : nil)
                }
                page(scope, toAdd: toAdd)
            }
        }
        .background(alignment: .top) { CinemaAmbientTopWash(tint: trimmedQuery.isEmpty ? nil : tint) }
        .background(Theme.Colors.background)
        .task { await model.loadMoviesIfNeeded() }
        .onDeletion { results.forget($0) }
        // `task(id:)` cancels the previous search.
        .task(id: Attempt(text: trimmedQuery, number: attempts)) { await results.searchLibrary(trimmedQuery, in: model) }
        .task(id: Asked(text: trimmedQuery, server: model.requests.address, isSignedIn: model.requests.isSignedIn)) {
            await results.searchOutside(trimmedQuery, in: model)
        }
        .task(id: firstPicture(scope, toAdd: toAdd)) { await colourTheLight(firstPicture(scope, toAdd: toAdd)) }
    }

    @ViewBuilder
    private func page(_ scope: SearchScope, toAdd: [RequestableTitle]) -> some View {
        if scope != .toAdd, let problem = results.problem {
            ErrorStateView(title: tr("Search failed"), message: problem, retry: { attempts += 1 })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if scope != .toAdd, results.sections.isEmpty, results.hasNothing || results.isLocalFallback {
            VStack {
                if results.isLocalFallback { offlineNotice.padding(.top, Theme.Spacing.lg) }
                ContentUnavailableView.search(text: trimmedQuery).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    if results.isLocalFallback, scope != .toAdd { offlineNotice.padding(.horizontal, Theme.Spacing.screenMargin) }
                    switch scope {
                    case .all: ForEach(results.sections, content: shelves)
                    case .section(let id): if let section = results.sections.first(where: { $0.id == id }) { grid(section) }
                    case .toAdd: MissingTitles(titles: toAdd, results: results).padding(.horizontal, Theme.Spacing.screenMargin)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Theme.Spacing.lg)
                .musicMiniBarBottomClearance()
            }
            // Another page, which starts at its top.
            .id(scope)
        }
    }

    private var offlineNotice: some View {
        Label("Server unreachable: results limited to items saved on this Mac.", systemImage: "wifi.slash")
            .font(.callout).foregroundStyle(Theme.Colors.warning)
    }

    /// A row for the library, and one for its episodes.
    @ViewBuilder
    private func shelves(_ section: SearchSection) -> some View {
        let (posters, episodes) = (section.posters, section.episodes)
        let open = { results.chosen = .section(section.id) }
        if !posters.isEmpty {
            let ratio = Movie.commonCardAspectRatio(of: posters)
            Shelf(title: section.title, count: SearchSection.count(posters.count), open: open, cardWidth: Theme.Layout.posterWidth) {
                ForEach(posters, id: \.id) { item in
                    RouteLink(value: searchRoute(for: item)) {
                        ShelfCard(base: Theme.Layout.posterWidth) {
                            PosterCard(movie: item, aspectRatio: ratio, subtitle: item.yearText).frame(width: $0)
                        }
                    }
                    .buttonStyle(CardButtonStyle())
                }
            }
            .environment(\.folderSymbol, section.folderSymbol)
        }
        if !episodes.isEmpty {
            Shelf(title: posters.isEmpty ? section.title : tr("Episodes"), count: SearchSection.count(episodes.count), open: open,
                  cardWidth: Self.episodeWidth) {
                ForEach(episodes, id: \.id) { episode in
                    RouteLink(value: Route.movie(episode.id)) {
                        ShelfCard(base: Self.episodeWidth) { ContinueCard(movie: episode, width: $0) }
                    }
                    .buttonStyle(CardButtonStyle())
                }
            }
        }
    }

    private static let episodeWidth: CGFloat = 250

    private func grid(_ section: SearchSection) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            let (posters, episodes) = (section.posters, section.episodes)
            if !posters.isEmpty {
                PosterGrid(items: posters, columnRange: Self.columns, route: searchRoute, subtitle: \.yearText)
            }
            if !episodes.isEmpty {
                if !posters.isEmpty { SearchHeader(title: tr("Episodes"), count: SearchSection.count(episodes.count)).padding(.top, 16) }
                ForEach(episodes, id: \.id) { episode in
                    RouteLink(value: Route.movie(episode.id)) { EpisodeResultRow(episode: episode) }
                        .buttonStyle(CardButtonStyle())
                }
            }
        }
        .environment(\.folderSymbol, section.folderSymbol)
        .padding(.horizontal, Theme.Spacing.screenMargin)
    }

    // MARK: The light at the top of the page

    private func firstPicture(_ scope: SearchScope, toAdd: [RequestableTitle]) -> URL? {
        let item: Movie? = switch scope {
        case .toAdd: nil
        case .all: results.sections.first?.items.first
        case .section(let id): results.sections.first { $0.id == id }?.items.first
        }
        // The same as on its card: it is already there.
        return scope == .toAdd ? toAdd.first?.posterUrl.flatMap(URL.init(string:)) : item.flatMap { model.imageURL($0, .primary, height: 600) }
    }

    private func colourTheLight(_ picture: URL?) async {
        var colour: Color?
        if let picture, let image = try? await ImageCache.shared.loadImage(forKey: ImageCache.shared.cacheKey(for: picture), from: picture) {
            colour = image.mainColour.map(Color.init(nsColor:))
        }
        guard !Task.isCancelled else { return }
        withAnimation(Theme.Motion.hero) { tint = colour }
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.Colors.textSecondary)
            TextField("Movies, series, music, books…", text: $query)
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
            if results.isSearching || model.isLoadingMovies {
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
        .padding(.bottom, trimmedQuery.isEmpty ? 26 : 12)
    }

    private var explorationView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !model.latestByLibrary.isEmpty {
                    ForEach(model.latestByLibrary, id: \.library.id) { row in
                        let ratio = Movie.commonCardAspectRatio(of: row.items)
                        let isMusic = row.library.collectionType?.lowercased() == "music"
                        Shelf(title: tr("Recently added in \(row.library.name)"), cardWidth: Theme.Layout.posterWidth) {
                            ForEach(row.items, id: \.id) { movie in
                                RouteLink(value: Route.browse(movie, inMusicLibrary: isMusic)) {
                                    ShelfCard(base: Theme.Layout.posterWidth) {
                                        PosterCard(movie: movie, aspectRatio: ratio).frame(width: $0)
                                    }
                                }
                                .buttonStyle(CardButtonStyle())
                            }
                        }
                        .environment(\.folderSymbol, row.library.folderSymbol)
                    }
                } else if !model.latest.isEmpty {
                    let recentItems = Array(model.latest.prefix(12))
                    let ratio = Movie.commonCardAspectRatio(of: recentItems)
                    Shelf(title: tr("Recently added"), cardWidth: Theme.Layout.posterWidth) {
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
}

extension SearchView {
    /// A song or an album opens its artist's page; everything else its own page.
    func searchRoute(for item: Movie) -> Route {
        item.opensArtistPage ? .artist(ofItem: item.id) : .movie(item.id)
    }
}

/// Title of a group of results, with their number.
struct SearchHeader: View {
    let title: String
    let count: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title).font(Theme.Typography.section).foregroundStyle(Theme.Colors.textPrimary)
            if let count { Text(count).font(.system(size: 15)).monospacedDigit().foregroundStyle(Theme.Colors.textTertiary) }
        }
        .lineLimit(1)
    }
}

extension Movie {
    var yearText: String { productionYear.map(String.init) ?? "" }
}

extension NSImage {
    /// The average of the picture, made livelier: the average of a poster is close to grey. Nil for black and white.
    var mainColour: NSColor? {
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let picture = cgImage(forProposedRect: nil, context: nil, hints: nil), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(picture, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let average = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        guard average.saturationComponent > 0.08 else { return nil }
        return NSColor(hue: average.hueComponent, saturation: min(1, average.saturationComponent * 1.6), brightness: 0.8, alpha: 1)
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
        // "Dune 2021", as on the server.
        let typed = searchWords(text: query)
        return movies.filter {
            $0.name.localizedStandardContains(query) || $0.genres.contains { g in g.localizedStandardContains(query) }
                || ($0.overview?.localizedStandardContains(query) ?? false)
                || (typed.year != nil && typed.year == $0.productionYear && $0.name.localizedStandardContains(typed.words))
        }
    }
}

/// An episode found by its name: of which series, and what happens in it.
struct EpisodeResultRow: View {
    @Environment(AppModel.self) private var model
    let episode: Movie
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 16) {
            AsyncArtwork(url: model.episodeThumbnailURL(episode, height: 540), blurHash: episode.primaryBlurHash, contentMode: .fill)
                .frame(width: 144, height: 81)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(episode.name).font(.headline).lineLimit(1)
                Text([PlaylistText.details(of: episode), episode.infoLine].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let overview = episode.cleanOverview {
                    Text(overview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .foregroundStyle(.tertiary)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(isHovered ? Theme.Colors.surface : Color.clear))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}
