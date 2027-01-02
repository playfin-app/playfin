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
        // Its page, wherever it is: another one may have been opened over it meanwhile.
        closePage(.movie(item.id))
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
        deletedIds.formUnion(known.values.filter(isGone).map(\.id) + [id])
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
