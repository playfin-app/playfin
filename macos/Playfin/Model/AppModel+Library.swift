import Foundation
import os

/// Libraries, their items, seasons, episodes, the movie list and refreshing.
extension AppModel {

    /// Loads the libraries configured on the Jellyfin server (Movies, Series, Cartoons...).
    func loadLibraries(_ client: JellyfinClient? = nil) async {
        guard let client = client ?? self.client else { return }
        if libraries.isEmpty {
            let cached = await client.cachedUserViews()
            guard self.client === client else { return }
            if !cached.isEmpty && libraries.isEmpty {
                self.libraries = cached
                if selectedLibraryId == nil {
                    selectedLibraryId = cached.first?.id
                }
            }
        }
        do {
            let fresh = try await client.userViews()
            guard self.client === client else { return }
            self.libraries = fresh
            if selectedLibraryId == nil || !fresh.contains(where: { $0.id == selectedLibraryId }) {
                selectedLibraryId = fresh.first?.id
            }
        } catch {
            if isSessionExpired(error) { fail(error, for: client); return }
            // offline mode: keep the cached libraries
        }
        async let latest: Void = loadLatestByLibrary(client)
        async let favorites: Void = loadFavorites(client)
        _ = await (latest, favorites)
    }

    /// "Favourites" row: the copy first, then the server.
    func loadFavorites(_ client: JellyfinClient) async {
        if favorites.isEmpty {
            let cached = await client.cachedFavorites()
            if self.client === client, !cached.isEmpty {
                remember(cached)
                favorites = cached
            }
        }
        guard let fresh = try? await client.favorites(), self.client === client else { return }
        remember(fresh)
        favorites = fresh
    }

    /// One "Recently added" row per library: the copy first, then the server (in parallel).
    func loadLatestByLibrary(_ client: JellyfinClient) async {
        let views = Array(libraries.prefix(8))
        guard !views.isEmpty else { return }
        if latestByLibrary.isEmpty {
            var cached: [LibraryLatest] = []
            for view in views {
                let items: [Movie]
                if view.collectionType?.lowercased() == "books" {
                    // Never flash raw MP3 chapters from `/Items/Latest`: use cached top-level folders first.
                    let folders = await client.cachedLibraryItems(parentId: view.id)
                    items = Array(folders.sorted { ($0.dateCreated ?? "") > ($1.dateCreated ?? "") }.prefix(20))
                } else {
                    items = await client.cachedLatestInLibrary(parentId: view.id)
                }
                if !items.isEmpty { cached.append(LibraryLatest(library: view, items: items)) }
            }
            if self.client === client, !cached.isEmpty {
                remember(cached.flatMap(\.items))
                latestByLibrary = cached
            }
        }
        // The audiobooks take many requests: the other rows do not wait for them.
        func publish(_ fresh: [Int: [Movie]]) {
            guard self.client === client else { return }
            let rows = views.enumerated().compactMap { index, view -> LibraryLatest? in
                let items = fresh[index] ?? latestByLibrary.first { $0.library.id == view.id }?.items ?? []
                return items.isEmpty ? nil : LibraryLatest(library: view, items: items)
            }
            guard !rows.isEmpty else { return }
            remember(rows.flatMap(\.items))
            latestByLibrary = rows
        }
        let quickRows = views.filter { $0.collectionType?.lowercased() != "books" }.count
        await withTaskGroup(of: (Int, [Movie]).self) { group in
            for (index, view) in views.enumerated() {
                if view.collectionType?.lowercased() == "books" {
                    group.addTask { (index, await Self.latestAudiobooks(in: view.id, client: client)) }
                } else {
                    group.addTask { (index, (try? await client.latestInLibrary(parentId: view.id, limit: 20)) ?? []) }
                }
            }
            var fresh: [Int: [Movie]] = [:]
            for await (index, items) in group {
                fresh[index] = items
                let quickDone = fresh.keys.filter { views[$0].collectionType?.lowercased() != "books" }.count
                if quickDone == quickRows { publish(fresh) }
            }
        }
    }

    /// Jellyfin's `/Items/Latest` does not group multi-file audiobooks: it returns individual MP3 chapters.
    /// Instead, walk the library's top-level folders (authors or books) and collect the actual audiobooks
    /// (book folders or standalone `.m4b` files), sorted by newest `DateCreated` first.
    private static func latestAudiobooks(in libraryId: String, client: JellyfinClient) async -> [Movie] {
        guard let page = try? await client.libraryItems(
            parentId: libraryId, startIndex: 0, limit: 200,
            sortBy: "DateCreated", sortOrder: "Descending", includeItemTypes: nil
        ) else { return [] }

        let topLevel = page.items
        guard !topLevel.isEmpty else { return [] }

        // One request per folder, a few at a time: up to 200 at once kept the server (and the posters) waiting.
        let resolved = await topLevel.concurrentMap(limit: 6) { item -> [Movie] in
            guard item.isContainer else { return [item] }
            let sub = (try? await client.libraryItems(
                parentId: item.id, startIndex: 0, limit: 200,
                sortBy: "DateCreated", sortOrder: "Descending", includeItemTypes: nil
            ))?.items ?? []
            return AudiobookGrouping.books(inside: item, children: sub)
        }.flatMap { $0 }

        var seen = Set<String>()
        let unique = resolved.filter { seen.insert($0.id).inserted }
        let sorted = unique.sorted {
            let lhs = $0.dateCreated ?? ""
            let rhs = $1.dateCreated ?? ""
            if lhs != rhs { return lhs > rhs }
            return $0.effectiveSortName.localizedStandardCompare($1.effectiveSortName) == .orderedAscending
        }
        return Array(sorted.prefix(20))
    }

    /// Loads the items of a library in pages with sorting.
    /// A series library must list the series, not their episodes.
    private func includeItemTypes(forLibrary libraryId: String) -> String? {
        switch libraries.first(where: { $0.id == libraryId })?.collectionType {
        case "tvshows": return "Series"
        case "movies": return "Movie"
        default: return nil
        }
    }

    /// Loads the WHOLE library from the server (in pages of 500) and keeps it on disk.
    /// The first page shows right away, the rest is added as it comes; search
    /// therefore covers the entire library as soon as loading is done.
    func loadLibraryItems(
        libraryId: String,
        reset: Bool = false,
        sortBy: String = "SortName",
        sortOrder: String = "Ascending",
        force: Bool = false
    ) async {
        guard let client else { return }

        let isSwitchingLibrary = loadedLibraryId != libraryId
        let sortChanged = sortBy != librarySort.sortBy || sortOrder != librarySort.sortOrder

        // List already up to date (same library, same sort, loaded recently): no new download.
        // Avoids downloading the whole library again each time one comes back from a page.
        if !isSwitchingLibrary, !sortChanged, !force, !libraryItems.isEmpty,
           let loadedAt = libraryLoadedAt, Date().timeIntervalSince(loadedAt) < Self.libraryFreshness {
            selectedLibraryId = libraryId
            return
        }
        guard isSwitchingLibrary || reset || sortChanged else { return }

        // Each call invalidates the previous ones: a late response must never overwrite the displayed list.
        libraryLoadGeneration += 1
        let generation = libraryLoadGeneration
        let isDefaultSort = sortBy == "SortName" && sortOrder == "Ascending"
        selectedLibraryId = libraryId

        if isSwitchingLibrary {
            loadedLibraryId = libraryId
            librarySort = (sortBy, sortOrder)
            libraryLoadedAt = nil
            // We empty the old list right away: otherwise the new grid would briefly show the items
            // of the previous library (movies) before those of the new one (series).
            libraryItems = []
            libraryTotalCount = 0
            isLoadingLibrary = true
            // Immediate display of the last complete list, while the server answers.
            let cached = isDefaultSort ? await client.cachedLibraryItems(parentId: libraryId) : []
            guard generation == libraryLoadGeneration else { return }
            remember(cached) // without this, opening a page from the cached list would do nothing
            libraryItems = cached.map(atKnownPlace)
            libraryTotalCount = UInt32(cached.count)
            isLoadingLibrary = cached.isEmpty
        } else {
            librarySort = (sortBy, sortOrder)
            isLoadingLibrary = libraryItems.isEmpty
        }
        isLoadingMoreLibraryItems = false

        // A list already displayed in this order (the same library, or the saved copy of a new one) stays as it is and is
        // replaced all at once at the end: the grid neither jumps nor shrinks to the first page. Otherwise we show the
        // pages as they come.
        let publishProgressively = (sortChanged && !isSwitchingLibrary) || libraryItems.isEmpty
        libraryLoadError = nil

        let types = includeItemTypes(forLibrary: libraryId)
        let pageSize: UInt32 = 500
        var loaded: [Movie] = []
        var seen = Set<String>()
        // Items received from the server, duplicates included: where the next page starts. `loaded.count`
        // (without the duplicates) would ask again for items already received.
        var received = 0

        do {
            while true {
                let page = try await client.libraryItems(
                    parentId: libraryId,
                    startIndex: UInt32(received),
                    limit: pageSize,
                    sortBy: sortBy,
                    sortOrder: sortOrder,
                    includeItemTypes: types
                )
                guard generation == libraryLoadGeneration else { return }
                remember(page.items)
                received += page.items.count
                for item in page.items where seen.insert(item.id).inserted {
                    loaded.append(item)
                }
                let done = page.items.isEmpty || received >= Int(page.totalRecordCount)
                if publishProgressively || done {
                    // Nothing new since the saved copy: the grid is not built again.
                    if libraryItems != loaded { libraryItems = loaded }
                    libraryTotalCount = max(page.totalRecordCount, UInt32(loaded.count))
                    isLoadingLibrary = false
                }
                if done { break }
                isLoadingMoreLibraryItems = true
            }
            isLoadingMoreLibraryItems = false
            libraryLoadedAt = Date()
            if isDefaultSort {
                await client.storeLibraryItems(parentId: libraryId, items: loaded)
            }
        } catch {
            guard generation == libraryLoadGeneration else { return }
            isLoadingLibrary = false
            isLoadingMoreLibraryItems = false
            // A saved copy stays displayed; without a copy, we explain instead of showing "empty library".
            if libraryItems.isEmpty { libraryLoadError = message(for: error) }
            if isSessionExpired(error) { fail(error, for: client) }
        }
    }

    /// Direct content of an item that groups others (author, album, folder), sorted by name.
    func children(of parentId: String, sortBy: String = "SortName") async -> [Movie] {
        guard let client else { return [] }
        var all: [Movie] = []
        var seen = Set<String>()
        var received = 0 // duplicates included (see `loadLibraryItems`)
        do {
            while true {
                let page = try await client.libraryItems(
                    parentId: parentId, startIndex: UInt32(received), limit: 500,
                    sortBy: sortBy, sortOrder: "Ascending", includeItemTypes: nil
                )
                remember(page.items, from: client)
                received += page.items.count
                for item in page.items where seen.insert(item.id).inserted { all.append(item) }
                if page.items.isEmpty || received >= Int(page.totalRecordCount) { break }
            }
        } catch {
            logger.error("Failed to load the content of a folder: \(error.localizedDescription, privacy: .private)")
            if isSessionExpired(error) { fail(error, for: client) }
        }
        guard self.client === client else { return all }
        let audioTracks = all.filter(\.isAudio)
        if !audioTracks.isEmpty {
            for track in audioTracks {
                audioSiblingsByItemId[track.id] = audioTracks
            }
        }
        return all
    }

    func cachedSeasons(for seriesId: String) async -> [Movie] {
        let list = await client?.cachedSeasons(seriesId: seriesId) ?? []
        remember(list)
        return list
    }

    func cachedEpisodes(for seriesId: String, seasonId: String) async -> [Movie] {
        let list = await client?.cachedEpisodes(seriesId: seriesId, seasonId: seasonId) ?? []
        remember(list)
        return list
    }

    /// Loads the list of seasons of a series.
    func seasons(for seriesId: String) async -> [Movie] {
        guard let client else { return [] }
        do {
            let list = try await client.seasons(seriesId: seriesId)
            remember(list, from: client)
            return list
        } catch {
            if isSessionExpired(error) { fail(error, for: client) }
            return []
        }
    }

    /// Loads the list of episodes for a given series and season.
    func episodes(for seriesId: String, seasonId: String) async -> [Movie] {
        guard let client else { return [] }
        do {
            let list = try await client.episodes(seriesId: seriesId, seasonId: seasonId)
            remember(list, from: client)
            return list
        } catch {
            if isSessionExpired(error) { fail(error, for: client) }
            return []
        }
    }

    /// At startup: only the disk cache (fast). The full download is done on demand.
    func loadCachedMovies(_ client: JellyfinClient) async {
        guard movies.isEmpty else { return }
        let cached = await client.cachedMovies()
        if self.client === client, movies.isEmpty { setMovies(cached) }
    }

    /// Downloads the list of all movies, but only when a screen needs it (Search, Movies)
    /// and if the last copy is more than 10 minutes old (or if `force`).
    func loadMoviesIfNeeded(force: Bool = false) async {
        guard let client, !isLoadingMovies else { return }
        if !force, let loadedAt = moviesLoadedAt, Date().timeIntervalSince(loadedAt) < 600 { return }
        isLoadingMovies = true
        defer { isLoadingMovies = false }
        await loadCachedMovies(client)
        do {
            let fresh = try await client.movies()
            if self.client === client {
                setMovies(fresh)
                moviesLoadedAt = Date()
            }
        } catch {
            if isSessionExpired(error) { fail(error, for: client) }
        }
    }

    func refresh() async {
        guard let client else { return }
        hdrIdsCache = [:]
        do {
            let home = try await client.home()
            guard self.client === client else { return }
            setHome(home)
            isServerUnreachable = false
            stopBackgroundProber()
            await sendOfflineReports(client)
        } catch {
            guard self.client === client else { return }
            if isSessionExpired(error) { fail(error, for: client); return }
            let outcome = handleAsyncOperationError(error, for: client) {
                isServerUnreachable = true
                startBackgroundProber()
                return .offline
            }
            _ = outcome
            return
        }
        await loadLibraries(client)
        if selectedSection == .search || selectedSection == .movies { await loadMoviesIfNeeded(force: true) }
        if let currentId = selectedLibraryId {
            await loadLibraryItems(
                libraryId: currentId, reset: true,
                sortBy: librarySort.sortBy, sortOrder: librarySort.sortOrder, force: true
            )
        }
    }

    func setHome(_ home: Home) {
        // What was finished offline is no longer to be continued, even if the server does not know it yet.
        remember(home.resume + home.nextUp + home.latest)
        let isLeft = { (item: Movie) in self.downloads.pendingPositions[item.id] == nil || !item.isWatched }
        resume = withBooksInProgress(home.resume.map(atKnownPlace).filter(isLeft))
        nextUp = home.nextUp.map(atKnownPlace).filter(isLeft)
        latest = home.latest
    }

    private func setMovies(_ list: [Movie]) {
        movies = list
        remember(list)
    }

    func clearMetadataCache() {
        client?.clearCache()
        gridCache = [:]
        hdrIdsCache = [:]
        movies = []
        libraryItems = []
        loadedLibraryId = nil
        libraryLoadedAt = nil
        moviesLoadedAt = nil
    }
}

/// Resolves a top-level Audiobooks folder into the actual audiobooks inside it, without ever
/// leaking individual chapter MP3 files into the Home "Recently added" shelf.
enum AudiobookGrouping {
    /// Minimum duration (90 minutes) for multiple files inside one folder to be treated as
    /// distinct standalone audiobooks (e.g. multiple `.m4b` books by the same author) rather than chapters.
    private static let standaloneBookMinTicks: Int64 = 90 * 60 * 10_000_000

    static func books(inside folder: Movie, children: [Movie]) -> [Movie] {
        guard !children.isEmpty else { return [folder] }
        // Author / series folder containing book subfolders (plus any single-file books): return those books.
        if children.contains(where: \.isContainer) {
            return children
        }
        // Non-audio items (eBooks or mixed eBooks + audiobooks): never collapse them as multi-part audio chapters.
        if !children.allSatisfy(\.isAudio) {
            return children
        }
        // Author folder with a single audiobook file (e.g. `Albert Camus / La peste.m4b`): return the book itself.
        if children.count == 1 {
            return children
        }
        // Multiple audio files in one folder: only expand if every file looks like a full standalone audiobook.
        let looksLikeChapters = children.contains { item in
            let trimmed = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let startsWithNumber = trimmed.first?.isNumber == true
            let hasChapterSuffix = trimmed.range(of: #"[-–]\s*\d+\s*$"#, options: .regularExpression) != nil
            return startsWithNumber || hasChapterSuffix || item.indexNumber != nil
        }
        let allLongBooks = children.allSatisfy { ($0.runTimeTicks ?? 0) >= standaloneBookMinTicks }
        if !looksLikeChapters && allLongBooks {
            return children
        }
        return [folder]
    }
}

extension Array where Element: Sendable {
    /// Transforms every element, at most `limit` at the same time. The order is kept.
    func concurrentMap<T: Sendable>(limit: Int, _ transform: @escaping @Sendable (Element) async -> T) async -> [T] {
        await withTaskGroup(of: (Int, T).self) { group in
            var next = 0
            func startNext() {
                guard next < count else { return }
                let index = next
                let element = self[index]
                next += 1
                group.addTask { (index, await transform(element)) }
            }
            for _ in 0..<Swift.max(1, limit) { startNext() }
            var results: [(Int, T)] = []
            for await result in group {
                results.append(result)
                startNext()
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}

/// Lets at most `limit` requests run at the same time; the others wait their turn, in order.
actor RequestGate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { free = max(1, limit) }

    func run<T: Sendable>(_ request: @Sendable () async -> T) async -> T {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        let result = await request()
        // The place goes straight to the next one waiting.
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
        return result
    }
}
