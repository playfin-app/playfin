import Foundation

extension AppModel {
    /// May this account delete this title from the server? No, when it cannot be asked.
    func canDelete(_ id: String) async -> Bool {
        guard let client, !isServerUnreachable else { return false }
        return (try? await client.canDelete(itemId: id)) ?? false
    }

    /// Deletes a title from the server, with its files. Returns the message to show if it was not done.
    func deleteFromServer(_ item: Movie) async -> String? {
        guard let client, !isServerUnreachable else { return tr("The server could not be reached.") }
        guard ![playback?.movie, musicPlayback?.movie].contains(where: { $0?.isPart(of: item.id) ?? false }) else {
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
        forgetDeleted(item.id)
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

    /// Out of everything on screen, without waiting for the server. What was downloaded on this Mac stays.
    private func forgetDeleted(_ id: String) {
        let isGone = { (movie: Movie) in movie.isPart(of: id) }
        let ids = Set(known.values.filter(isGone).map(\.id) + [id])
        // Closes their pages too, wherever they are (see `LibraryView`).
        deletedIds.formUnion(ids)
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
    }
}

private extension Movie {
    /// This title, or an episode, a season or a file of it.
    func isPart(of id: String) -> Bool { [self.id, seriesId, seasonId, parentId].contains(id) }
}
