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
            offlineAlertMessage = "Nothing to play in this list."
            return
        }
        // The same item twice in a list: played once, otherwise its second place would lead back to the first one.
        var seen = Set<String>()
        let queue = playable.map(\.element).filter { $0.isAudio == first.element.isAudio && seen.insert($0.id).inserted }
        if first.element.isAudio {
            playAudioQueue(queue, startingAt: queue.firstIndex { $0.id == first.element.id } ?? 0, shuffle: shuffle)
            return
        }
        play(first.element, queue: shuffle ? [first.element] + queue.filter { $0.id != first.element.id }.shuffled() : queue)
    }

    /// The video being played comes from a list: the next one of the list follows it.
    var isPlayingVideoQueue: Bool {
        guard let id = playback?.movie.id else { return false }
        return videoQueue.contains { $0.id == id }
    }

    /// Does something follow the current video by itself? (setting, for an episode or a list)
    var goesOnAutomatically: Bool {
        settings.values.autoPlayNext && (playback?.movie.itemType == "Episode" || isPlayingVideoQueue)
    }

    // MARK: Reading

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

    /// Applies a change on the server. Returns the message to show if it failed.
    func changeList(_ kind: ListKind, _ change: @MainActor (JellyfinClient) async throws -> Void) async -> String? {
        guard let client, !isServerUnreachable else { return "Changing a list requires a connection to the Jellyfin server." }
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
        await refreshLists(kind)
        return nil
    }

    static func listMessage(for error: Error, kind: ListKind) -> String {
        let name = kind == .playlist ? "playlist" : "collection"
        return switch error as? JellyfinError {
        case .Forbidden: "You are not allowed to change this \(name)."
        case .NotFound: "This \(name) no longer exists."
        case .Network, .ServerUnreachable: "The server could not be reached."
        default: "The \(name) could not be changed."
        }
    }

    /// The first playlist makes its library appear on the server, and the library shown may list what has just changed.
    private func refreshLists(_ kind: ListKind) async {
        listsRevision &+= 1
        guard let client else { return }
        if !libraries.contains(where: { $0.collectionType?.lowercased() == kind.libraryType }) {
            guard let fresh = try? await client.userViews(), self.client === client else { return }
            libraries = fresh
        }
        guard let shown = loadedLibraryId,
              libraries.first(where: { $0.id == shown })?.collectionType?.lowercased() == kind.libraryType else { return }
        await loadLibraryItems(libraryId: shown, reset: true, sortBy: librarySort.sortBy, sortOrder: librarySort.sortOrder, force: true)
    }
}

/// Positions in a list that is reordered (pure functions, tested).
enum ListOrder {
    /// Final place of the item moved by a drag. SwiftUI gives the place where it is dropped, counted with the item still
    /// at its old place; the server wants its place once moved.
    static func finalIndex(from source: Int, droppedAt destination: Int) -> Int {
        destination > source ? destination - 1 : destination
    }
}
