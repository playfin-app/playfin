import SwiftUI

enum MovieSortOption: String, CaseIterable, Identifiable {
    case titleAsc = "Title (A → Z)"
    case titleDesc = "Title (Z → A)"
    case dateAdded = "Recently added"
    case yearDesc = "Year (newest)"
    case yearAsc = "Year (oldest)"
    case ratingDesc = "Top rated"
    case durationDesc = "Longest"

    var id: String { rawValue }

    /// The raw values are saved in the preferences: they do not change with the language.
    var label: String {
        switch self {
        case .titleAsc: tr("Title (A → Z)")
        case .titleDesc: tr("Title (Z → A)")
        case .dateAdded: tr("Recently added")
        case .yearDesc: tr("Year (newest)")
        case .yearAsc: tr("Year (oldest)")
        case .ratingDesc: tr("Top rated")
        case .durationDesc: tr("Longest")
        }
    }

    var icon: String {
        switch self {
        case .titleAsc, .titleDesc: return "arrow.up.arrow.down"
        case .dateAdded: return "clock.arrow.circlepath"
        case .yearDesc, .yearAsc: return "calendar"
        case .ratingDesc: return "star.fill"
        case .durationDesc: return "hourglass"
        }
    }
}

extension MovieSortOption {
    /// `SortBy` / `SortOrder` parameters of the Jellyfin API for this sort.
    var serverParameters: (sortBy: String, sortOrder: String) {
        switch self {
        case .titleAsc: return ("SortName", "Ascending")
        case .titleDesc: return ("SortName", "Descending")
        case .dateAdded: return ("DateCreated", "Descending")
        case .yearDesc: return ("PremiereDate", "Descending")
        case .yearAsc: return ("PremiereDate", "Ascending")
        case .ratingDesc: return ("CommunityRating", "Descending")
        case .durationDesc: return ("Runtime", "Descending")
        }
    }
}

/// Size of the posters in the grid (choice is remembered).
enum CardSize: String, CaseIterable, Identifiable {
    case small = "Small"
    case medium = "Medium"
    case large = "Large"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: tr("Small")
        case .medium: tr("Medium")
        case .large: tr("Large")
        }
    }

    /// Minimum and maximum width of a column (calibrated to Apple TV macOS grid proportions).
    var columnRange: (min: CGFloat, max: CGFloat) {
        switch self {
        case .small: return (130, 160)
        case .medium: return (168, 200)
        case .large: return (215, 255)
        }
    }

    /// Image height requested from the server for this poster size (Retina screen: ×2).
    var imageHeight: UInt32 {
        switch self {
        case .small: return 360
        case .medium: return 500
        case .large: return 650
        }
    }

    var icon: String {
        switch self {
        case .small: return "square.grid.3x3"
        case .medium: return "square.grid.2x2"
        case .large: return "square"
        }
    }
}

enum WatchFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unwatched = "Unwatched"
    case inProgress = "In progress"
    case watched = "Watched"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: tr("All")
        case .unwatched: tr("Unwatched")
        case .inProgress: tr("In progress")
        case .watched: tr("Watched (titles)")
        }
    }

    var icon: String {
        switch self {
        case .all: return "line.3.horizontal.decrease.circle"
        case .unwatched: return "circle"
        case .inProgress: return "circle.lefthalf.filled"
        case .watched: return "checkmark.circle.fill"
        }
    }
}

/// Sort and filters of each library, kept between visits and launches.
struct LibraryPreferences: Equatable {
    var sort: MovieSortOption = .titleAsc
    var watchFilter: WatchFilter = .all
    var genre: String?
    var media = MediaFilters()

    private static func key(_ libraryId: String, _ name: String) -> String { "library.\(libraryId).\(name)" }

    @MainActor static func load(libraryId: String, from defaults: UserDefaults = AppModel.userDefaults) -> LibraryPreferences {
        LibraryPreferences(
            sort: defaults.string(forKey: key(libraryId, "sort")).flatMap(MovieSortOption.init(rawValue:)) ?? .titleAsc,
            watchFilter: defaults.string(forKey: key(libraryId, "watchFilter")).flatMap(WatchFilter.init(rawValue:)) ?? .all,
            genre: defaults.string(forKey: key(libraryId, "genre")),
            media: MediaFilters(
                decade: defaults.object(forKey: key(libraryId, "decade")) as? Int,
                minimumRating: defaults.object(forKey: key(libraryId, "minimumRating")) as? Int,
                picture: defaults.string(forKey: key(libraryId, "picture")).flatMap(MediaFilters.Picture.init(rawValue:))
            )
        )
    }

    @MainActor func save(libraryId: String, to defaults: UserDefaults = AppModel.userDefaults) {
        defaults.set(sort.rawValue, forKey: Self.key(libraryId, "sort"))
        defaults.set(watchFilter.rawValue, forKey: Self.key(libraryId, "watchFilter"))
        defaults.set(genre, forKey: Self.key(libraryId, "genre"))
        defaults.set(media.decade, forKey: Self.key(libraryId, "decade"))
        defaults.set(media.minimumRating, forKey: Self.key(libraryId, "minimumRating"))
        defaults.set(media.picture?.rawValue, forKey: Self.key(libraryId, "picture"))
    }

    /// Letter sections and A–Z bar: title order (A → Z or Z → A), no search or genre. The same in every library, whatever its size.
    static func showsLetterSections(sort: MovieSortOption, search: String, genre: String?) -> Bool {
        (sort == .titleAsc || sort == .titleDesc) && search.isEmpty && genre == nil
    }
}

/// Movie library grid with sorting, advanced filters and an alphabet jump bar.
struct MoviesGridView: View {
    @Environment(AppModel.self) private var model

    @State private var search = ""
    @State private var sortOption: MovieSortOption = .titleAsc
    @State private var watchFilter: WatchFilter = .all
    @State private var selectedGenre: String? = nil
    @State private var media = MediaFilters()

    @State private var content: GridContent?
    @State private var gridScroller = PosterGridScroller()

    private var allGenresWithCounts: [(genre: String, count: Int)] { content?.genres ?? [] }
    private var filteredMovies: [Movie] { content?.filtered ?? [] }
    private var activeLetters: Set<String> { content?.activeLetters ?? [] }

    private var gridQuery: GridQuery {
        GridQuery(
            search: search, watchFilter: watchFilter,
            genre: selectedGenre ?? model.selectedGenreFilter, media: media, localSort: sortOption,
            lettersDescending: sortOption == .titleDesc
        )
    }

    private struct ContentKey: Hashable {
        let query: GridQuery
        let revision: Int
        /// End of a load that left the list empty: built then, not stuck on the loading view.
        let isLoading: Bool
    }

    private var hasActiveFilters: Bool {
        watchFilter != .all || selectedGenre != nil || model.selectedGenreFilter != nil || !search.isEmpty || media.isActive
    }

    @AppStorage("libraryCardSize") private var cardSizeRaw = CardSize.medium.rawValue

    private var showsLetterSections: Bool {
        LibraryPreferences.showsLetterSections(sort: sortOption, search: search, genre: selectedGenre ?? model.selectedGenreFilter)
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            VStack(spacing: 0) {
                FilterToolbar(
                    title: tr("Movies"),
                    totalCount: model.movies.count,
                    filteredCount: filteredMovies.count,
                    sortOption: $sortOption,
                    watchFilter: $watchFilter,
                    selectedGenre: Binding(
                        get: { selectedGenre ?? model.selectedGenreFilter },
                        set: { newValue in
                            selectedGenre = newValue
                            model.selectedGenreFilter = newValue
                        }
                    ),
                    genres: allGenresWithCounts,
                    media: $media,
                    mediaChoices: content?.mediaChoices ?? MediaFilters.Choices(),
                    shown: filteredMovies,
                    hasActiveFilters: hasActiveFilters,
                    onResetFilters: {
                        media = MediaFilters()
                        watchFilter = .all
                        selectedGenre = nil
                        model.selectedGenreFilter = nil
                        search = ""
                    },
                    search: $search,
                    searchPrompt: tr("Filter…")
                )

                // Still loading with nothing to show: not "No matching movie" for a split second.
                if content == nil {
                    LoadingStateView()
                } else if filteredMovies.isEmpty {
                    ContentUnavailableView {
                        Label("No matching movie", systemImage: "film.stack")
                    } description: {
                        Text("Change your filters or try another search term.")
                    } actions: {
                        if hasActiveFilters {
                            Button("Reset filters") {
                                media = MediaFilters()
                                watchFilter = .all
                                selectedGenre = nil
                                model.selectedGenreFilter = nil
                                search = ""
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        if let content {
                            PosterGrid(content: content, showsLetterSections: showsLetterSections,
                                       cardSize: CardSize(rawValue: cardSizeRaw) ?? .medium, scroller: gridScroller)
                                .padding(.horizontal, Theme.Spacing.screenMargin)
                                .padding(.trailing, showsLetterSections ? 28 : 0) // room for the alphabet bar
                                .padding(.vertical, 16)
                        }

                        MusicMiniBarBottomSpacer()
                    }
                }
            }

            // Vertical alphabet bar (PlxNative / Plex style)
            if showsLetterSections {
                AlphabetJumpBar(activeLetters: activeLetters, isDescending: sortOption == .titleDesc) { letter in
                    gridScroller.scroll(to: letter)
                }
                .padding(.trailing, 6)
            }
        }
        .background(Theme.Colors.background)
        .animation(Theme.Motion.fade, value: content == nil)
        .onAppear {
            if content == nil, let cached = model.gridCache["movies"], cached.query == gridQuery {
                content = cached.content
            }
        }
        .task { await model.loadMoviesIfNeeded() }
        .task(id: ContentKey(query: gridQuery, revision: model.moviesRevision, isLoading: model.isLoadingMovies)) {
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            // Still loading with nothing yet: the grid already shown (or the loading view) stays.
            if model.isLoadingMovies && model.movies.isEmpty { return }
            let items = model.movies
            let query = gridQuery
            guard let hdrIds = await model.hdrIds(for: $media, in: nil) else { return }
            let built = await Task.detached(priority: .userInitiated) {
                GridContentBuilder.build(items: items, query: query, hdrIds: hdrIds)
            }.value
            guard !Task.isCancelled else { return }
            content = built
            model.gridCache["movies"] = AppModel.CachedGrid(query: query, content: built)
        }
    }
}

/// Header pinned while scrolling, for each letter.
struct LetterSectionHeader: View {
    /// Fixed, so that the grid can work out its height (see `PosterGridLayout`).
    static let height: CGFloat = 38

    let letter: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(letter)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)

            Text("\(count)")
                .font(.system(size: 13))
                .foregroundStyle(Theme.Colors.textTertiary)

            Spacer()
        }
        .frame(height: Self.height)
        .background(Theme.Colors.background)
    }
}

/// Tailors library filter pills, status labels, and sort options to the library's media kind.
enum LibraryFilterProfile: Equatable {
    case video
    case audiobooks
    case books
    case music

    static func resolve(collectionType: String?, name: String? = nil, items: [Movie] = []) -> Self {
        switch collectionType?.lowercased() {
        case "music", "musicvideos", "playlists":
            return .music
        case "audiobooks":
            return .audiobooks
        case "movies", "tvshows":
            return .video
        case "books":
            return resolveBooksOrAudiobooks(name: name, items: items)
        default:
            break
        }
        if let name {
            if name.localizedCaseInsensitiveContains("music") || name.localizedCaseInsensitiveContains("musique") {
                return .music
            }
            if name.localizedCaseInsensitiveContains("audiobook") || name.localizedCaseInsensitiveContains("livre audio") {
                return .audiobooks
            }
            if name.localizedCaseInsensitiveContains("book") || name.localizedCaseInsensitiveContains("livre") {
                return .books
            }
        }
        if !items.isEmpty {
            if items.allSatisfy({ $0.isMusicArtist || $0.isMusicAlbum || $0.isMusicTrack }) { return .music }
            if items.allSatisfy(\.isAudioBook) { return .audiobooks }
            if items.allSatisfy(\.isBook) { return .books }
        }
        return .video
    }

    private static func resolveBooksOrAudiobooks(name: String?, items: [Movie]) -> Self {
        let hasAudio = items.contains(where: \.isAudio)
        let hasBooks = items.contains(where: \.isBook)
        if hasAudio && !hasBooks { return .audiobooks }
        if hasBooks && !hasAudio { return .books }
        if let name,
           name.localizedCaseInsensitiveContains("audiobook")
            || name.localizedCaseInsensitiveContains("audio") {
            return .audiobooks
        }
        return .books
    }

    var showsStatusFilter: Bool { self != .music }

    var statusSectionTitle: String {
        switch self {
        case .audiobooks: return tr("Listening status")
        case .books: return tr("Reading status")
        case .video, .music: return tr("Watch status")
        }
    }

    var sizeSectionTitle: String {
        self == .video ? tr("Poster size") : tr("Cover size")
    }

    var sortOptions: [MovieSortOption] {
        switch self {
        case .music:
            return [.titleAsc, .titleDesc, .dateAdded]
        case .audiobooks:
            return [.titleAsc, .titleDesc, .dateAdded, .yearDesc, .yearAsc, .durationDesc]
        case .books:
            return [.titleAsc, .titleDesc, .dateAdded, .yearDesc, .yearAsc]
        case .video:
            return MovieSortOption.allCases
        }
    }

    func label(for filter: WatchFilter) -> String {
        switch self {
        case .audiobooks:
            switch filter {
            case .all: return tr("All")
            case .unwatched: return tr("Unlistened")
            case .inProgress: return tr("In progress")
            case .watched: return tr("Listened (titles)")
            }
        case .books:
            switch filter {
            case .all: return tr("All")
            case .unwatched: return tr("Unread")
            case .inProgress: return tr("In progress")
            case .watched: return tr("Read")
            }
        case .video, .music:
            return filter.label
        }
    }

    func label(for option: MovieSortOption) -> String {
        guard self == .music else { return option.label }
        switch option {
        case .titleAsc: return tr("Name (A → Z)")
        case .titleDesc: return tr("Name (Z → A)")
        default: return option.label
        }
    }
}

/// Minimal Cinema Pure library header: bold title + count on the left, clean monochrome glass filter/sort pills on the right.
struct FilterToolbar: View {
    var title: String = tr("Library")
    var filterProfile: LibraryFilterProfile = .video
    let totalCount: Int
    let filteredCount: Int
    @Binding var sortOption: MovieSortOption
    @Binding var watchFilter: WatchFilter
    @Binding var selectedGenre: String?
    let genres: [(genre: String, count: Int)]
    var media: Binding<MediaFilters>?
    var mediaChoices = MediaFilters.Choices()
    /// Titles on screen, for "Surprise me".
    var shown: [Movie] = []
    let hasActiveFilters: Bool
    let onResetFilters: () -> Void
    @Binding var search: String
    let searchPrompt: String
    @AppStorage("libraryCardSize") private var cardSizeRaw = CardSize.medium.rawValue
    @State private var isSearchExpanded = false
    /// Last title proposed by "Surprise me".
    @State private var lastSurprise: String?
    @Environment(AppModel.self) private var model: AppModel?

    private var cardSize: CardSize { CardSize(rawValue: cardSizeRaw) ?? .medium }

    private var genreOrStatusMenuTitle: String {
        if let selectedGenre { return selectedGenre }
        if filterProfile.showsStatusFilter && (watchFilter == .inProgress || watchFilter == .watched) {
            return filterProfile.label(for: watchFilter)
        }
        return genres.isEmpty ? tr("Status") : tr("Genre")
    }

    private var isGenreOrStatusHighlighted: Bool {
        selectedGenre != nil || (filterProfile.showsStatusFilter && (watchFilter == .inProgress || watchFilter == .watched))
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if totalCount > 0 {
                    Text(hasActiveFilters ? "\(filteredCount) / \(totalCount)" : "\(totalCount)")
                        .font(.system(size: 21, weight: .regular))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(minWidth: 100, alignment: .leading)

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                if filterProfile.showsStatusFilter {
                    quickPill(
                        filterProfile.label(for: .all),
                        isSelected: watchFilter == .all && selectedGenre == nil && media?.wrappedValue.isActive != true
                    ) {
                        watchFilter = .all
                        selectedGenre = nil
                        media?.wrappedValue = MediaFilters()
                    }

                    quickPill(filterProfile.label(for: .unwatched), isSelected: watchFilter == .unwatched) {
                        watchFilter = watchFilter == .unwatched ? .all : .unwatched
                    }
                }

                if filterProfile.showsStatusFilter || !genres.isEmpty {
                    Menu {
                        if filterProfile.showsStatusFilter {
                            Section(filterProfile.statusSectionTitle) {
                                ForEach(WatchFilter.allCases) { filter in
                                    Button {
                                        watchFilter = filter
                                    } label: {
                                        HStack {
                                            Text(filterProfile.label(for: filter))
                                            if watchFilter == filter { Image(systemName: "checkmark") }
                                        }
                                    }
                                }
                            }
                        }
                        if !genres.isEmpty {
                            Section("Genre") {
                                Button {
                                    selectedGenre = nil
                                } label: {
                                    HStack {
                                        Text("All genres")
                                        if selectedGenre == nil { Image(systemName: "checkmark") }
                                    }
                                }
                                ForEach(genres, id: \.genre) { g in
                                    Button {
                                        selectedGenre = g.genre
                                    } label: {
                                        HStack {
                                            Text("\(g.genre) (\(g.count))")
                                            if selectedGenre == g.genre { Image(systemName: "checkmark") }
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        glassMenuLabel(genreOrStatusMenuTitle, isHighlighted: isGenreOrStatusHighlighted)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                if let media, filterProfile == .video, !mediaChoices.isEmpty {
                    MediaFilterMenu(filters: media, choices: mediaChoices)
                }

                Menu {
                    ForEach(filterProfile.sortOptions) { option in
                        Button {
                            sortOption = option
                        } label: {
                            HStack {
                                Text(filterProfile.label(for: option))
                                if sortOption == option { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    Divider()
                    Section(filterProfile.sizeSectionTitle) {
                        ForEach(CardSize.allCases) { size in
                            Button {
                                cardSizeRaw = size.rawValue
                            } label: {
                                HStack {
                                    Text(size.label)
                                    if cardSize == size { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                } label: {
                    glassMenuLabel(shortSortLabel(sortOption), isHighlighted: sortOption != .titleAsc)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()

                if filterProfile == .video, !shown.isEmpty, !isSearchExpanded, search.isEmpty {
                    Button {
                        guard let movie = Surprise.pick(from: shown, except: lastSurprise) else { return }
                        lastSurprise = movie.id
                        model?.openPage(.movie(movie.id))
                    } label: {
                        Image(systemName: "dice")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .frame(width: 30, height: 30)
                            .background(CinemaGlassCircle(borderOpacity: 0.2, shadowRadius: 0))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help("Surprise me: a title at random among these")
                    .accessibilityLabel("Surprise me")
                }

                if isSearchExpanded || !search.isEmpty {
                    GridSearchField(text: $search, prompt: searchPrompt, onCollapse: {
                        withAnimation(Theme.Motion.standard) {
                            search = ""
                            isSearchExpanded = false
                        }
                    })
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
                } else {
                    Button {
                        withAnimation(Theme.Motion.standard) { isSearchExpanded = true }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .frame(width: 30, height: 30)
                            .background(CinemaGlassCircle(borderOpacity: 0.2, shadowRadius: 0))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help("Filter this library")
                    .accessibilityLabel("Filter this library")
                }

                if hasActiveFilters {
                    Button(action: onResetFilters) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .frame(width: 28, height: 28)
                            .background(CinemaGlassCircle(borderOpacity: 0.2, shadowRadius: 0))
                    }
                    .buttonStyle(PressableButtonStyle())
                    .help("Reset filters")
                    .accessibilityLabel("Reset filters")
                }
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, Theme.Spacing.floatingNavTopInset)
        .padding(.bottom, 16)
        .background(alignment: .top) { CinemaAmbientTopWash() }
        .zIndex(1)
    }

    private func quickPill(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 14)
                .padding(.vertical, 6.5)
                .background(
                    Capsule()
                        .fill(isSelected ? Theme.Colors.surfaceSelected : Theme.Colors.surface)
                        .overlay(
                            Capsule().strokeBorder(
                                isSelected ? Theme.Colors.glassBorder : Theme.Colors.hairline,
                                lineWidth: 0.8
                            )
                        )
                )
        }
        .buttonStyle(PressableButtonStyle())
        .fixedSize()
    }

    private func glassMenuLabel(_ title: String, isHighlighted: Bool) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 12.5, weight: isHighlighted ? .semibold : .medium))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9.5, weight: .semibold))
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(isHighlighted ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6.5)
        .background(
            Capsule()
                .fill(isHighlighted ? Theme.Colors.surfaceSelected : Theme.Colors.surface)
                .overlay(
                    Capsule().strokeBorder(
                        isHighlighted ? Theme.Colors.glassBorder : Theme.Colors.hairline,
                        lineWidth: 0.8
                    )
                )
        )
    }

    private func shortSortLabel(_ option: MovieSortOption) -> String {
        switch option {
        case .titleAsc: return "A–Z"
        case .titleDesc: return "Z–A"
        case .dateAdded: return tr("Recent")
        case .yearDesc: return tr("Newest")
        case .yearAsc: return tr("Oldest")
        case .ratingDesc: return tr("Top rated")
        case .durationDesc: return tr("Longest")
        }
    }
}

/// Sleek expandable frosted glass inline filter field for library grids.
struct GridSearchField: View {
    @Binding var text: String
    let prompt: String
    var onCollapse: (() -> Void)?
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.Colors.textSecondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.Colors.textPrimary)
                .focused($isFocused)
                .onAppear { isFocused = true }
            Button {
                if let onCollapse { onCollapse() } else { text = "" }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.Colors.textSecondary)
            .help("Close filter")
            .accessibilityLabel("Close filter")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(width: 168)
        .background(CinemaGlassCapsule(borderOpacity: 0.24, shadowRadius: 8))
    }
}

/// Adaptive vertical alphabet jump bar (A-Z) that scales dynamically to fit available window height.
struct AlphabetJumpBar: View {
    let activeLetters: Set<String>
    /// Z at the top, like the grid sorted from Z to A.
    var isDescending = false
    let onSelectLetter: (String) -> Void

    private static let alphabet: [String] = ["#"] + (65...90).map { String(UnicodeScalar($0)) }

    var body: some View {
        GeometryReader { geo in
            let available = geo.size.height
            // Dynamically scale letter buttons and spacing to avoid overflowing compact windows
            let verticalPadding: CGFloat = available < 420 ? 8 : 16
            let usableHeight = max(180, available - verticalPadding)
            let itemHeight = min(15, max(8.5, (usableHeight - 26 * 1.5) / 27))
            let fontSize = min(10.5, max(7.5, itemHeight - 2.5))
            let spacing: CGFloat = available < 420 ? 1 : 2

            VStack(spacing: spacing) {
                ForEach(isDescending ? Self.alphabet.reversed() : Self.alphabet, id: \.self) { letter in
                    let isActive = activeLetters.contains(letter)
                    Button {
                        if isActive { onSelectLetter(letter) }
                    } label: {
                        Text(letter)
                            .font(.system(size: fontSize, weight: isActive ? .bold : .regular))
                            .foregroundStyle(isActive ? .primary : .tertiary)
                            .frame(width: 18, height: itemHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!isActive)
                }
            }
            .padding(.vertical, verticalPadding / 2)
            .padding(.horizontal, 2)
            .background(Capsule().fill(Theme.Colors.surface))
            .shadow(color: .black.opacity(0.18), radius: 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .frame(width: 22)
    }
}
