import SwiftUI

/// Titles deleted, and how many times: put back in the same place, a title keeps its identifier and can be deleted again.
struct Deletions: Equatable {
    private var times: [String: Int] = [:]

    mutating func add(_ ids: Set<String>) { for id in ids { times[id, default: 0] += 1 } }

    func ids(since former: Deletions) -> Set<String> { Set(times.filter { $0.value != former.times[$0.key] }.keys) }
}

private struct DeletionObserver: ViewModifier {
    @Environment(AppModel.self) private var model
    let forget: (Set<String>) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: model.deletions) { former, all in
            let ids = all.ids(since: former)
            if !ids.isEmpty { forget(ids) }
        }
    }
}

extension View {
    /// Titles have just been deleted from the server: a page that is open still holds them in its own lists.
    func onDeletion(_ forget: @escaping (Set<String>) -> Void) -> some View { modifier(DeletionObserver(forget: forget)) }
}

extension AppModel {
    /// May this account delete this title from the server? No, when it cannot be asked.
    func canDelete(_ id: String) async -> Bool {
        guard let client, !isServerUnreachable else { return false }
        return (try? await client.canDelete(itemId: id)) ?? false
    }

    /// Deletes a title from the server, with its files. Returns the message to show if it was not done.
    func deleteFromServer(_ item: Movie) async -> String? {
        guard let client, !isServerUnreachable else { return tr("The server could not be reached.") }
        let ids = titles(in: item.id)
        guard ![playback?.movie, musicPlayback?.movie].contains(where: { $0?.isPart(ofAny: ids) ?? false }) else {
            return tr("“\(item.name)” is being played. Stop it first.")
        }
        do {
            try await client.deleteItem(itemId: item.id)
        } catch JellyfinError.NotFound {
            // Already gone: this is what was wanted.
        } catch {
            guard self.client === client else { return nil }
            if isSessionExpired(error) {
                fail(error, for: client)
                return nil
            }
            return Self.deletionMessage(for: error)
        }
        guard self.client === client else { return nil }
        forgetDeleted(titles(in: item.id))
        Task { await refresh() }
        return nil
    }

    static func deletionMessage(for error: Error) -> String {
        switch error as? JellyfinError {
        case .Network, .ServerUnreachable: tr("The server did not answer: this title may be deleted or not. Look again once it is back.")
        case .Forbidden: tr("You are not allowed to delete this title from the server.")
        default: tr("The server could not delete this title.")
        }
    }

    /// A title and all that is known in it: seasons, episodes, the files of a book, even in folders of their own.
    private func titles(in id: String) -> Set<String> {
        var ids: Set<String> = [id]
        while true {
            let more = known.values.filter { !ids.contains($0.id) && $0.isPart(ofAny: ids) }.map(\.id)
            guard !more.isEmpty else { return ids }
            ids.formUnion(more)
        }
    }

    /// Out of everything on screen, without waiting for the server. What was downloaded on this Mac stays.
    private func forgetDeleted(_ ids: Set<String>) {
        let isGone = { (movie: Movie) in movie.isPart(ofAny: ids) }
        // Closes their pages too, wherever they are (see `LibraryView`).
        deletions.add(ids)
        removeFromSpotlight(ids)
        // The place in a book would bring it back among those in progress, and the choice of the banner its title.
        for id in ids where !downloads.downloadedIds.contains(id) { bookPlaces.forget(id) }
        if let choice = savedFeaturedChoice, !ids.isDisjoint(with: choice.ids) {
            let left = choice.ids.filter { !ids.contains($0) }
            savedFeaturedChoice = left.isEmpty ? nil : FeaturedChoice(ids: left, chosenAt: choice.chosenAt)
        }
        // The playlists and the collections that held it.
        listsRevision &+= 1
        resume.removeAll(where: isGone)
        nextUp.removeAll(where: isGone)
        latest.removeAll(where: isGone)
        favorites.removeAll(where: isGone)
        featured.removeAll(where: isGone)
        if movies.contains(where: isGone) { movies.removeAll(where: isGone) }
        if libraryItems.contains(where: isGone) { libraryItems.removeAll(where: isGone) }
        latestByLibrary = latestByLibrary.map { row in LibraryLatest(library: row.library, items: row.items.filter { !isGone($0) }) }
            .filter { !$0.items.isEmpty }
        gridCache = [:]
        for key in Array(relatedCache.keys) { relatedCache[key]?.similar.removeAll(where: isGone) }
        // What comes after the title being played.
        videoQueue.removeAll(where: isGone)
        if upNext.map(isGone) == true { upNext = nil }
        if previousEpisode.map(isGone) == true { previousEpisode = nil }
        if musicQueue.contains(where: isGone) {
            musicQueue.removeAll(where: isGone)
            if let song = musicPlayback?.movie { findNeighbours(of: song) }
        }
    }
}

private extension Movie {
    /// One of these titles, or an episode, a season or a file of one.
    func isPart(ofAny ids: Set<String>) -> Bool { [id, seriesId, seasonId, parentId].contains { $0.map(ids.contains) ?? false } }
}
