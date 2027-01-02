import Foundation
import os

/// Place in an audiobook that the server does not keep: Jellyfin forgets the first five minutes, and counts a book as finished when
/// less than five are left (see `core/src/progress.rs` for the rule of the app).
struct BookPlace: Codable, Equatable {
    let ticks: Int64
    /// The server already counted the book as finished before: it says nothing new by still saying so.
    let wasWatched: Bool

    /// Minutes of Jellyfin, at both ends of a book. An administrator can change them: what the server answers decides, not this.
    private static let edge = Int64(5 * 60 * ticksPerSecond)

    /// Will the server forget it?
    static func isForgotten(ticks: Int64, of runTimeTicks: Int64?) -> Bool {
        ticks < edge || runTimeTicks.map { $0 - ticks < edge } ?? false
    }

    /// Does this place still count, for a book that the server describes this way? Otherwise it was listened to, or marked, elsewhere.
    func counts(for book: Movie) -> Bool {
        if book.isWatched { return wasWatched || ticks >= Self.edge || (book.runTimeTicks.map { $0 - ticks < Self.edge } ?? false) }
        guard (book.userData?.playbackPositionTicks ?? 0) == 0 else { return false }
        // Near its end, the server would have said "finished": it was marked as not listened since.
        return ticks < Self.edge
    }
}

/// Those of the open profile. On this Mac only, and kept after a sign-out, like the bookmarks.
@MainActor
final class BookPlaces {
    private(set) var all: [String: BookPlace] = [:]
    private var file: URL?
    private let logger = Logger(subsystem: "com.playfin.app", category: "BookPlaces")

    func open(profile: String, in directory: URL = AppPaths.supportDirectory) {
        let folder = directory.appendingPathComponent("book-places", isDirectory: true)
        // The identifiers come from the server: nothing that leads to another folder.
        let name = String(profile.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let file = folder.appendingPathComponent("\(name).json")
        guard file != self.file else { return }
        close()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            all = try SavedFile.read([String: BookPlace].self, at: file).content ?? [:]
            self.file = file
        } catch {
            logger.error("Could not read the places: \(error.localizedDescription, privacy: .private)")
        }
    }

    func close() {
        file = nil
        all = [:]
    }

    /// The player is there now. `wasWatched`: as the server said before.
    func reached(_ ticks: Int64, in book: Movie, wasWatched: Bool) {
        let isKept = ticks > Int64(5 * ticksPerSecond) && !isFinished(positionTicks: ticks, runTimeTicks: book.runTimeTicks, itemType: book.itemType)
            && BookPlace.isForgotten(ticks: ticks, of: book.runTimeTicks)
        // A place already kept hides what the server says: it is the one that remembers it.
        let wasWatched = wasWatched || all[book.id]?.wasWatched == true
        set(isKept ? BookPlace(ticks: ticks, wasWatched: wasWatched) : nil, for: book.id)
    }

    func forget(_ id: String) { set(nil, for: id) }

    private func set(_ place: BookPlace?, for id: String) {
        guard all[id] != place else { return }
        all[id] = place
        guard let file else { return }
        do {
            try JSONEncoder().encode(all).write(to: file, options: .atomic)
        } catch {
            logger.error("Could not save the places: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// The book at the place kept here, if it still counts. Otherwise the place is not deleted: this may be an old copy of the book,
    /// read before the server answers.
    func apply(to item: Movie) -> Movie {
        guard item.isAudioBook, let place = all[item.id], place.counts(for: item) else { return item }
        return item.stopped(atTicks: place.ticks)
    }
}

extension AppModel {
    /// An item as the server gives it, at the place reached since: without the server, or that it does not keep.
    func atKnownPlace(_ item: Movie) -> Movie {
        downloads.pendingPositions[item.id] != nil ? downloads.withPendingPosition(item) : bookPlaces.apply(to: item)
    }

    /// Books in progress that the server does not know of, after its own ones.
    func withBooksInProgress(_ list: [Movie]) -> [Movie] {
        list + bookPlaces.all.keys.sorted().filter { id in !list.contains { $0.id == id } }.compactMap { id in known[id].map(atKnownPlace) }
            .filter(\.isInProgress)
    }

    /// At launch, nothing is known of them yet but their place.
    func loadBooksInProgress(_ client: JellyfinClient) async {
        for id in bookPlaces.all.keys.sorted().prefix(20) where known[id] == nil {
            guard let book = try? await client.itemDetails(itemId: id), self.client === client else { continue }
            remember([book])
        }
        let complete = withBooksInProgress(resume)
        if complete.count != resume.count { resume = complete }
    }
}
