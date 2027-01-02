import Foundation
import os

/// Known items, details, watched state, search and image URLs.
extension AppModel {

    /// Same as `remember`, for the answer of a request: ignored if another profile was opened meanwhile.
    func remember(_ list: [Movie], from client: JellyfinClient) {
        if self.client === client { remember(list) }
    }

    func remember(_ list: [Movie]) {
        var changed: [(String, Movie)] = []
        for received in list {
            var item = atKnownPlace(received)
            let old = known[item.id]
            // The lists do not include the cast: we keep the one from an already loaded record.
            if item.people.isEmpty, let old, !old.people.isEmpty { item.people = old.people }
            if old != item { changed.append((item.id, item)) }
        }
        // Nothing changed: we do not write, so as not to wake the views that observe `known`.
        guard !changed.isEmpty else { return }
        known.merge(changed, uniquingKeysWith: { _, new in new })
        let shown = changed.filter { changedItems[$0.0] != nil }
        if !shown.isEmpty { changedItems.merge(shown, uniquingKeysWith: { _, new in new }) }
    }

    /// Everything a person appears in (actor, director), for the person page.
    func itemsWithPerson(_ personId: String) async throws -> [Movie] {
        guard let client else { return [] }
        let items = try await client.itemsWithPerson(personId: personId)
        remember(items, from: client)
        return items
    }

    /// Loads the full record (with the cast) of an item and updates `known`.
    func loadDetails(of id: String) async {
        guard let client, known[id]?.people.isEmpty ?? true else { return }
        if let detailed = try? await client.itemDetails(itemId: id), self.client === client {
            known[id] = atKnownPlace(detailed)
        }
    }

    // MARK: Media actions

    /// Watched button of the pages: watched ↔ unwatched.
    func toggleWatched(_ movie: Movie) async {
        await setWatched(movie, watched: !movie.isWatched)
    }

    /// Marks an item as watched, or as unwatched, on the server and updates the interface immediately.
    /// "Unwatched" also forgets the position (Jellyfin resets it): a started item starts again from the beginning.
    func setWatched(_ movie: Movie, watched: Bool) async {
        guard let client else { return }

        // The user's choice is more recent than a position reached offline.
        let pending = downloads.pendingPositions[movie.id]
        downloads.discardReports(for: movie.id)
        bookPlaces.forget(movie.id)

        // Immediate local optimistic update
        var updatedMovie = movie
        let optimistic = UserData(playbackPositionTicks: 0, played: watched, playedPercentage: watched ? 100.0 : nil,
                                  isFavorite: movie.isFavorite)
        updatedMovie.userData = optimistic

        let removedResume = resume.firstIndex(where: { $0.id == movie.id }).map { (index: $0, item: resume[$0]) }
        let removedNextUp = nextUp.firstIndex(where: { $0.id == movie.id }).map { (index: $0, item: nextUp[$0]) }
        replaceEverywhere(updatedMovie)
        // No longer in progress either way: out of "Continue watching".
        resume.removeAll(where: { $0.id == movie.id })
        if watched { nextUp.removeAll(where: { $0.id == movie.id }) }

        do {
            if watched {
                try await client.markAsPlayed(itemId: movie.id)
            } else {
                try await client.markAsUnplayed(itemId: movie.id)
            }
            if self.client === client { markEpisodes(of: movie, watched: watched) }
            // Another episode comes next.
            if movie.seriesId != nil || movie.isSeries { await reloadHome(client) }
        } catch {
            // Another profile was opened meanwhile: this answer no longer concerns the app.
            guard self.client === client else { return }
            if let pending { downloads.queueReport(itemId: movie.id, kind: "stopped", ticks: pending) }
            if isSessionExpired(error) {
                fail(error, for: client)
                return
            }
            logger.error("Failed to mark watched / unwatched: \(error.localizedDescription, privacy: .private)")
            // Roll back only if the displayed state is still the optimistic update
            // (otherwise another user action came in meanwhile).
            guard self.movie(id: movie.id)?.userData == optimistic else { return }
            replaceEverywhere(movie)
            if let removedResume, !resume.contains(where: { $0.id == movie.id }) {
                resume.insert(removedResume.item, at: min(removedResume.index, resume.count))
            }
            if let removedNextUp, !nextUp.contains(where: { $0.id == movie.id }) {
                nextUp.insert(removedNextUp.item, at: min(removedNextUp.index, nextUp.count))
            }
        }
    }

    /// The server marks every episode of a series (or season) with it: those already known follow.
    private func markEpisodes(of parent: Movie, watched: Bool) {
        guard parent.isSeries || parent.isSeason else { return }
        let children = known.values.filter { $0.id != parent.id && ($0.seriesId == parent.id || $0.seasonId == parent.id) }
        remember(children.map { child in
            var updated = child
            updated.userData = UserData(playbackPositionTicks: 0, played: watched, playedPercentage: watched ? 100.0 : nil,
                                        isFavorite: child.isFavorite)
            return updated
        })
        let ids = Set(children.map(\.id))
        resume.removeAll { ids.contains($0.id) }
        if watched { nextUp.removeAll { ids.contains($0.id) } }
    }

    /// Heart button of the pages: adds to or removes from the favourites, on the server and at once in the interface.
    func toggleFavorite(_ movie: Movie) async {
        guard let client else { return }
        let favorite = !movie.isFavorite
        var updated = movie
        var data = movie.userData ?? UserData(playbackPositionTicks: 0, played: false, playedPercentage: nil)
        data.isFavorite = favorite
        updated.userData = data
        let oldFavorites = favorites
        replaceEverywhere(updated)
        // Removed first in both cases: a page a little behind the server must not add it twice.
        favorites.removeAll(where: { $0.id == movie.id })
        if favorite { favorites.insert(updated, at: 0) }

        do {
            if favorite {
                try await client.markAsFavorite(itemId: movie.id)
            } else {
                try await client.unmarkAsFavorite(itemId: movie.id)
            }
        } catch {
            guard self.client === client else { return }
            if isSessionExpired(error) {
                fail(error, for: client)
                return
            }
            logger.error("Failed to change the favourite: \(error.localizedDescription, privacy: .private)")
            // Roll back only if nobody changed it again meanwhile.
            guard self.movie(id: movie.id)?.isFavorite == favorite else { return }
            replaceEverywhere(movie)
            favorites = oldFavorites
        }
    }

    /// Replaces an item in all the lists that display it, without reloading from the server.
    func replaceEverywhere(_ received: Movie) {
        let updated = atKnownPlace(received)
        remember([updated])
        changedItems[updated.id] = known[updated.id]
        if let idx = featured.firstIndex(where: { $0.id == updated.id }) { featured[idx] = updated }
        if let idx = movies.firstIndex(where: { $0.id == updated.id }) { movies[idx] = updated }
        if let idx = libraryItems.firstIndex(where: { $0.id == updated.id }) { libraryItems[idx] = updated }
        if let idx = resume.firstIndex(where: { $0.id == updated.id }) { resume[idx] = updated }
        if let idx = nextUp.firstIndex(where: { $0.id == updated.id }) { nextUp[idx] = updated }
        if let idx = latest.firstIndex(where: { $0.id == updated.id }) { latest[idx] = updated }
        if let idx = favorites.firstIndex(where: { $0.id == updated.id }) { favorites[idx] = updated }
    }

    enum SearchOutcome {
        /// By library, with the collections and the playlists after them.
        case results([SearchSection])
        /// Server unreachable: saved movies only.
        case localOnly([SearchSection])
        case failed(String)
    }

    /// What each library gives at most.
    static let searchLimit = 60

    /// Search in every library via the server; offline, in the movies already saved.
    func search(_ term: String) async -> SearchOutcome {
        guard let client else { return .failed(tr("No server connected.")) }
        if isServerUnreachable { return .localOnly(await localSearch(term, client: client)) }
        do {
            let found = try await searchLibraries(term, client: client)
            remember(found.flatMap(\.items), from: client)
            return .results(found)
        } catch let error as JellyfinError {
            switch error {
            case .Network, .ServerUnreachable:
                return .localOnly(await localSearch(term, client: client))
            default:
                return .failed(message(for: error))
            }
        } catch {
            return .failed(message(for: error))
        }
    }

    private func searchLibraries(_ term: String, client: JellyfinClient) async throws -> [SearchSection] {
        let limit = UInt32(Self.searchLimit)
        // As they are now: the list can change before the answers come.
        let libraries = libraries
        // Not read yet.
        if libraries.isEmpty { return SearchGrouping.sections(from: try await client.search(term: term, limit: limit)) }
        // Nil: the collections and the playlists.
        let places: [UserView?] = libraries + [nil]
        let found = try await withThrowingTaskGroup(of: (Int, [Movie]).self) { group in
            for (index, library) in places.enumerated() {
                group.addTask { (index, try await client.searchLibrary(term: term, library: library, limit: limit)) }
            }
            return try await group.reduce(into: [Int: [Movie]]()) { $0[$1.0] = $1.1 }
        }
        let sections = libraries.enumerated().map { SearchSection(title: $1.name, items: found[$0] ?? [], library: $1) }
        // Some servers also have a library of collections, or of playlists.
        let shown = Set(sections.flatMap(\.items).map(\.id))
        let others = (found[libraries.count] ?? []).filter { !shown.contains($0.id) }
        return sections.filter { !$0.items.isEmpty } + SearchGrouping.sections(from: others)
    }

    private func localSearch(_ term: String, client: JellyfinClient) async -> [SearchSection] {
        if movies.isEmpty { movies = await client.cachedMovies() }
        let found = MovieSearch.titleMatches(in: movies, query: term)
        remember(found)
        return SearchGrouping.sections(from: found)
    }

    func imageURL(_ movie: Movie, _ kind: ImageKind, height: UInt32) -> URL? {
        // Downloaded item: its images are on disk (immediate display, and offline).
        if kind != .logo, let path = downloads.localAssets[movie.id]?[kind == .primary ? "poster" : "backdrop"] {
            return URL(fileURLWithPath: path)
        }
        // Artists / containers without their own artwork reuse one of their albums' or children's covers.
        if kind == .primary, movie.imageTag(.primary) == nil, let fallback = fallbackArtwork[movie.id] {
            return client.flatMap {
                URL(string: $0.imageUrl(itemId: fallback.itemId, kind: .primary, maxHeight: height, tag: fallback.tag))
            }
        }
        // An episode has no poster or background of its own: we use those of its series.
        var itemId = movie.id
        if kind != .logo, !movie.isSeries, let seriesId = movie.seriesId, !seriesId.isEmpty {
            itemId = seriesId
        }
        let tag = movie.imageTag(kind)
        return client.flatMap { URL(string: $0.imageUrl(itemId: itemId, kind: kind, maxHeight: height, tag: tag)) }
    }

    /// Primary BlurHash of an item, falling back to its resolved album cover when an artist has no image.
    func blurHash(for movie: Movie) -> String? {
        movie.primaryBlurHash ?? fallbackArtwork[movie.id]?.blurHash
    }

    /// Registers a fallback cover for a parent (e.g. artist without an image) from its already-loaded children.
    func registerFallbackArtwork(for parentId: String, from candidates: [Movie]) {
        guard fallbackArtwork[parentId] == nil, let cover = Self.fallbackCover(from: candidates) else { return }
        fallbackArtwork[parentId] = cover
    }

    private static func fallbackCover(from candidates: [Movie]) -> FallbackArtwork? {
        let pick = candidates.first { $0.isMusicAlbum && $0.imageTag(.primary) != nil }
            ?? candidates.first { $0.imageTag(.primary) != nil }
        return pick.map { FallbackArtwork(itemId: $0.id, tag: $0.imageTag(.primary), blurHash: $0.primaryBlurHash) }
    }

    /// Asks for an album/child cover, once, for any artist or non-series container missing a primary image.
    /// The search does not belong to the card: a quick scroll cancelled it, and the cover then never came.
    func requestFallbackArtwork(for item: Movie) {
        // A playlist puts its own covers together (`PlaylistArtwork`).
        guard !item.isPlaylist, item.imageTag(.primary) == nil,
              item.isMusicArtist || (item.isContainer && !item.isSeries),
              fallbackArtwork[item.id] == nil,
              client != nil, !isServerUnreachable,
              fallbackArtworkRequested.insert(item.id).inserted else { return }
        fallbackArtworkQueue.append(item)
        // A few at a time: a page of artists asked for all its covers at once.
        guard fallbackArtworkWorkers < 3 else { return }
        fallbackArtworkWorkers += 1
        Task {
            // The last ones asked for first: they are the ones on screen.
            while let next = fallbackArtworkQueue.popLast() {
                let client = self.client
                let cover = await findFallbackArtwork(for: next)
                if let cover, self.client === client { publishFallbackArtwork(cover, for: next.id) }
            }
            fallbackArtworkWorkers -= 1
        }
    }

    /// Covers arriving close together are shown together: each change draws again every card without an image.
    private func publishFallbackArtwork(_ cover: FallbackArtwork, for id: String) {
        fallbackArtworkFound[id] = cover
        guard fallbackArtworkFound.count == 1 else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            let found = fallbackArtworkFound
            fallbackArtworkFound = [:]
            if !found.isEmpty { fallbackArtwork.merge(found) { current, _ in current } }
        }
    }

    private func findFallbackArtwork(for item: Movie) async -> FallbackArtwork? {
        // An artist: one light request is nearly always enough.
        if item.isMusicArtist, let cover = await albumCover(ofArtist: item.id, includeAppearances: false) { return cover }

        let directChildren = await children(of: item.id, sortBy: "PremiereDate,ProductionYear,SortName")
        if let cover = Self.fallbackCover(from: directChildren) { return cover }
        if item.isMusicArtist, let cover = await albumCover(ofArtist: item.id, includeAppearances: true) { return cover }

        // One extra hop for nested folders (e.g. author folder → collection folder → book with cover).
        guard let firstSub = directChildren.first(where: \.isContainer) else { return nil }
        return Self.fallbackCover(from: await children(of: firstSub.id, sortBy: "SortName"))
    }

    private func albumCover(ofArtist id: String, includeAppearances: Bool) async -> FallbackArtwork? {
        let albums = try? await client?.artistAlbums(artistId: id, includeAppearances: includeAppearances)
        return Self.fallbackCover(from: albums ?? [])
    }

    /// Fetches embedded chapter markers for a single-file audiobook:
    /// 1. In-memory session cache (instant, also populated whenever an audiobook plays in `MPVPlayerView`).
    /// 2. Jellyfin's `Chapters` API field (fast JSON check when populated).
    /// 3. Headless `libmpv` container probe (`MPVChapterProbe`), because Jellyfin does not extract
    ///    chapters for `.m4b` / `.mp3` `AudioBook` items into its database.
    func chapters(for item: Movie) async -> [AudiobookChapter] {
        if let cached = audiobookChaptersCache[item.id] { return cached }
        if let inFlight = chapterTasks[item.id] { return await inFlight.value }

        let task = Task<[AudiobookChapter], Never> { @MainActor in
            let totalSeconds = item.runTimeTicks.map { Double($0) / 10_000_000.0 }
            // A few at a time: an author's page asks for the chapters of all their books.
            let known: [ItemChapter] = await Self.chapterRequests.run { [client, isServerUnreachable] in
                guard let client, !isServerUnreachable else { return [] }
                return (try? await client.chapters(itemId: item.id)) ?? []
            }
            let serverChapters = AudiobookChapter.fromServer(known, totalDurationSeconds: totalSeconds)
            if !serverChapters.isEmpty {
                audiobookChaptersCache[item.id] = serverChapters
                return serverChapters
            }

            // Fallback: read embedded chapters directly from the local download or Jellyfin audio stream via libmpv.
            if let localPath = downloads.localFile(for: item.id) {
                let probed = await MPVChapterProbe.probe(url: localPath, httpHeader: "", totalDurationSeconds: totalSeconds)
                audiobookChaptersCache[item.id] = probed
                return probed
            }

            guard let client, !isServerUnreachable, let header = try? client.playbackHeader() else { return [] }
            let streamUrl = client.audioStreamUrl(itemId: item.id)
            let probed = await MPVChapterProbe.probe(url: streamUrl, httpHeader: header, totalDurationSeconds: totalSeconds)
            audiobookChaptersCache[item.id] = probed
            return probed
        }
        chapterTasks[item.id] = task
        let result = await task.value
        chapterTasks.removeValue(forKey: item.id)
        return result
    }

    private static let chapterRequests = RequestGate(limit: 3)

    /// Stores chapters already discovered by `MPVPlayerView` during active playback so detail pages display instantly.
    func cacheChapters(from mpvChapters: [ChapterItem], duration: Double, for itemId: String) {
        guard !mpvChapters.isEmpty else { return }
        let total = duration > 0 ? duration : (known[itemId]?.runTimeTicks.map { Double($0) / 10_000_000.0 })
        audiobookChaptersCache[itemId] = AudiobookChapter.fromMPVChapters(mpvChapters, totalDurationSeconds: total)
    }

    /// Artist page of a song or an album, by going up the library: song → album → artist, album → artist.
    /// Nil when there is no artist above (album at the root of the library): the item's own page is shown.
    func artistPageId(ofItem itemId: String) async -> String? {
        if known[itemId]?.parentId == nil { await loadDetails(of: itemId) }
        guard var item = movie(id: itemId) else { return nil }
        if item.isMusicTrack {
            guard let albumId = item.parentId, !isLibraryRoot(albumId) else { return nil }
            if known[albumId]?.parentId == nil { await loadDetails(of: albumId) }
            guard let album = movie(id: albumId) else { return albumId }
            item = album
        }
        guard let artistId = item.parentId, !isLibraryRoot(artistId) else {
            return item.id == itemId ? nil : item.id
        }
        return artistId
    }

    private func isLibraryRoot(_ id: String) -> Bool {
        id.isEmpty || libraries.contains { $0.id == id }
    }

    /// 16:9 thumbnail of an episode: its own image if it has one, otherwise its series' background.
    func episodeThumbnailURL(_ episode: Movie, height: UInt32) -> URL? {
        let local = downloads.localAssets[episode.id]
        if let path = local?["thumb"] { return URL(fileURLWithPath: path) }
        let ownTag = episode.imageTags.first { $0.kind == "Primary" }?.tag
        // Saved with a download: the background of the series, the same for all its episodes. Better than nothing without a
        // server, but no more.
        if let path = local?["backdrop"], isServerUnreachable || ownTag == nil || episode.itemType != "Episode" { return URL(fileURLWithPath: path) }
        guard let client else { return nil }
        if let tag = ownTag {
            return URL(string: client.imageUrl(itemId: episode.id, kind: .primary, maxHeight: height, tag: tag))
        }
        let seriesId = episode.seriesId.flatMap { $0.isEmpty ? nil : $0 } ?? episode.id
        return URL(string: client.imageUrl(
            itemId: seriesId, kind: .backdrop, maxHeight: height, tag: episode.parentBackdropImageTags.first
        ))
    }

    func personImageURL(_ personId: String, height: UInt32 = 200) -> URL? {
        client.flatMap { URL(string: $0.personImageUrl(personId: personId, maxHeight: height)) }
    }
}

/// Embedded chapter inside a single-file audiobook (`.m4b`, `.mp3`, etc.) returned by Jellyfin's `Chapters` field.
struct AudiobookChapter: Identifiable, Equatable, Hashable {
    let index: Int
    let name: String
    let startSeconds: Double
    let durationSeconds: Double?

    var id: Int { index }

    static func fromServer(_ chapters: [ItemChapter], totalDurationSeconds: Double? = nil) -> [AudiobookChapter] {
        fromMPVChapters(
            chapters.enumerated().map {
                ChapterItem(index: $0, title: $1.name ?? "", timeSeconds: Double($1.startPositionTicks) / ticksPerSecond)
            },
            totalDurationSeconds: totalDurationSeconds
        )
    }

    static func fromMPVChapters(_ items: [ChapterItem], totalDurationSeconds: Double? = nil) -> [AudiobookChapter] {
        guard !items.isEmpty else { return [] }
        return items.enumerated().map { idx, chapter in
            let trimmed = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmed.isEmpty ? tr("Chapter \(idx + 1)") : trimmed
            let start = max(0, chapter.timeSeconds)
            let end: Double? = (idx + 1 < items.count) ? max(0, items[idx + 1].timeSeconds) : totalDurationSeconds
            let duration = end.flatMap { $0 > start ? $0 - start : nil }
            return AudiobookChapter(index: idx, name: title, startSeconds: start, durationSeconds: duration)
        }
    }
}
