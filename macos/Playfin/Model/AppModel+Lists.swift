import Foundation

/// Playlists and collections: reading them, changing them, and playing a list in its order.
extension AppModel {
    /// Items to add to a playlist or a collection: opens the window to choose it.
    struct AddToListRequest: Identifiable, Equatable {
        let item: Movie
        var id: String { item.id }
    }

    enum ListKind {
        case playlist, collection

        var libraryType: String { self == .playlist ? "playlists" : "boxsets" }
    }

    // MARK: Playback

    /// Plays a list from one of its items. Videos then follow one another in the player, songs in the bottom bar: a list
    /// with both only goes on with the kind that was started.
    func playList(_ items: [Movie], startingAt index: Int = 0, shuffle: Bool = false) {
        let playable = items.enumerated().filter { $0.element.isDirectlyPlayable }
        guard let first = shuffle ? playable.randomElement() : playable.first(where: { $0.offset >= index }) else {
            offlineAlertMessage = tr("Nothing to play in this list.")
            return
        }
        let queue = ListOrder.queue(playable.filter { $0.element.isAudio == first.element.isAudio }.map { ($0.offset, $0.element) }, from: first.offset)
        if first.element.isAudio {
            playAudioQueue(queue, startingAt: queue.firstIndex { $0.id == first.element.id } ?? 0, shuffle: shuffle)
            return
        }
        play(first.element, queue: shuffle ? [first.element] + queue.filter { $0.id != first.element.id }.shuffled() : queue)
    }

    /// The video being played comes from a list: the next one of the list follows it.
    var isPlayingVideoQueue: Bool {
        guard let id = playback?.movie.id else { return false }
        if together.isActive { return together.hasNext || together.hasPrevious }
        return videoQueue.contains { $0.id == id }
    }

    /// Does something follow the current video by itself? (setting, for an episode or a list)
    var goesOnAutomatically: Bool {
        settings.values.autoPlayNext && (playback?.movie.itemType == "Episode" || isPlayingVideoQueue)
    }

    // MARK: Reading

    /// Every playlist (or collection) the user can see, nil if they could not be read.
    func lists(_ kind: ListKind) async -> [Movie]? {
        guard let client else { return nil }
        do {
            return try await (kind == .playlist ? client.playlists() : client.collections())
        } catch {
            if isSessionExpired(error) { fail(error, for: client) }
            return nil
        }
    }

    /// Content of a playlist in its order, nil if it could not be read.
    func playlistEntries(of playlistId: String) async -> [PlaylistEntry]? {
        guard let client else { return nil }
        do {
            let entries = try await client.playlistEntries(playlistId: playlistId, limit: nil)
            remember(entries.map(\.item), from: client)
            return entries
        } catch {
            if isSessionExpired(error) { fail(error, for: client) }
            return nil
        }
    }

    /// What may this account change besides its own playlists? Asked once per session.
    func loadListRights() async {
        guard listRights == nil, let client, let rights = try? await client.listRights(), self.client === client else { return }
        listRights = rights
    }

    // MARK: Changes

    /// Applies a change on the server. Returns the message to show if it failed. `deletes`: the list itself goes away.
    func changeList(_ kind: ListKind, deletes: Bool = false, _ change: @MainActor (JellyfinClient) async throws -> Void) async -> String? {
        guard let client, !isServerUnreachable else { return tr("Changing a list requires a connection to the Jellyfin server.") }
        do {
            try await change(client)
        } catch {
            guard self.client === client else { return nil }
            if isSessionExpired(error) {
                fail(error, for: client)
                return nil
            }
            return Self.listMessage(for: error, kind: kind)
        }
        guard self.client === client else { return nil }
        await refreshLists(kind, deleted: deletes)
        return nil
    }

    /// The new name shows everywhere at once: the library is only read again when it is the one on screen.
    func renamePlaylist(_ playlist: Movie, to name: String) async -> String? {
        await changeList(.playlist) { client in
            try await client.renamePlaylist(playlistId: playlist.id, name: name)
            guard self.client === client else { return }
            var renamed = self.movie(id: playlist.id) ?? playlist
            renamed.name = name
            self.replaceEverywhere(renamed)
        }
    }

    static func listMessage(for error: Error, kind: ListKind) -> String {
        let reason = error as? JellyfinError
        switch reason {
        case .Network, .ServerUnreachable: return tr("The server could not be reached.")
        default: break
        }
        switch (kind, reason) {
        case (.playlist, .Forbidden): return tr("You are not allowed to change this playlist.")
        case (.playlist, .NotFound): return tr("This playlist no longer exists.")
        case (.playlist, _): return tr("The playlist could not be changed.")
        case (.collection, .Forbidden): return tr("You are not allowed to change this collection.")
        case (.collection, .NotFound): return tr("This collection no longer exists.")
        case (.collection, _): return tr("The collection could not be changed.")
        }
    }

    /// The first playlist makes its library appear on the server, and the last one takes it away. The library shown may
    /// also list what has just changed.
    private func refreshLists(_ kind: ListKind, deleted: Bool) async {
        listsRevision &+= 1
        guard let client else { return }
        let isOfKind = { (view: UserView) in view.collectionType?.lowercased() == kind.libraryType }
        if deleted || !libraries.contains(where: isOfKind) {
            guard let fresh = try? await client.userViews(), self.client === client else { return }
            libraries = fresh
            if !fresh.contains(where: { $0.id == selectedLibraryId }) { selectedLibraryId = fresh.first?.id }
            // The rows of the home page may still show it.
            if deleted { Task { await loadLatestByLibrary(client) } }
        }
        // Its library was open under the page of the list: it no longer exists.
        if case .library(let id) = selectedSection, !libraries.contains(where: { $0.id == id }) { showSection(.home) }
        guard let shown = loadedLibraryId,
              libraries.first(where: { $0.id == shown })?.collectionType?.lowercased() == kind.libraryType else { return }
        await loadLibraryItems(libraryId: shown, reset: true, sortBy: librarySort.sortBy, sortOrder: librarySort.sortOrder, force: true)
    }
}

/// Positions in a list that is reordered (pure functions, tested).
enum ListOrder {
    /// Items to play one after the other, each one once: present twice, an item would lead back to its first place. The one
    /// that is started keeps the place where it was clicked, so what follows it is what follows it on screen.
    static func queue(_ items: [(place: Int, item: Movie)], from place: Int) -> [Movie] {
        guard let started = items.first(where: { $0.place == place })?.item else { return [] }
        var seen: Set<String> = [started.id]
        return items.compactMap { place == $0.place ? started : (seen.insert($0.item.id).inserted ? $0.item : nil) }
    }

    /// Puts back an item whose removal was refused, where it was in `before`. The other changes made since stay.
    static func putBack(_ item: Movie, in list: [Movie], as before: [Movie]) -> [Movie] {
        guard !list.contains(where: { $0.id == item.id }) else { return list }
        let shown = Set(list.map(\.id))
        let place = before.prefix { $0.id != item.id }.filter { shown.contains($0.id) }.count
        var result = list
        result.insert(item, at: place)
        return result
    }

    /// Final place of the item moved by a drag. SwiftUI gives the place where it is dropped, counted with the item still
    /// at its old place; the server wants its place once moved.
    static func finalIndex(from source: Int, droppedAt destination: Int) -> Int {
        destination > source ? destination - 1 : destination
    }
}
