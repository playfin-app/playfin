import Foundation
import Observation
import os

/// A moment of an audiobook to come back to.
struct Bookmark: Codable, Identifiable, Equatable {
    let id: UUID
    /// File of the book: a book in several parts has several.
    let itemId: String
    let seconds: Double
    /// Name of the chapter or of the part when it was made, until the user gives another one.
    var name: String
    let createdAt: Date
}

/// Bookmarks of the open profile. Jellyfin has nothing like it: they stay on this Mac, and are kept after a sign-out.
@MainActor
@Observable
final class BookmarksModel {
    private(set) var all: [Bookmark] = []
    @ObservationIgnored private var file: URL?
    private let logger = Logger(subsystem: "com.playfin.app", category: "Bookmarks")

    /// `profile`: see `AppModel.activeProfileKey`.
    func open(profile: String, in directory: URL = AppPaths.supportDirectory) {
        let folder = directory.appendingPathComponent("bookmarks", isDirectory: true)
        // The identifiers come from the server: nothing that leads to another folder.
        let name = String(profile.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let file = folder.appendingPathComponent("\(name).json")
        guard file != self.file else { return }
        self.file = file
        all = []
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            let data = try Data(contentsOf: file)
            do {
                all = try JSONDecoder().decode([Bookmark].self, from: data)
            } catch {
                // Kept aside: the next bookmark would write over it.
                let aside = folder.appendingPathComponent("\(name)-\(Int(Date().timeIntervalSince1970)).damaged")
                try FileManager.default.moveItem(at: file, to: aside)
                throw error
            }
        } catch {
            logger.error("Could not read the bookmarks: \(error.localizedDescription, privacy: .private)")
        }
    }

    func close() {
        file = nil
        all = []
    }

    /// Those of a book, in the order of its parts.
    func of(_ itemIds: [String]) -> [Bookmark] {
        itemIds.flatMap { id in all.filter { $0.itemId == id }.sorted { $0.seconds < $1.seconds } }
    }

    /// Nil if there is one already within two seconds, or if it could not be saved.
    @discardableResult
    func add(itemId: String, seconds: Double, name: String) -> Bookmark? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        guard !all.contains(where: { $0.itemId == itemId && abs($0.seconds - seconds) < 2 }) else { return nil }
        let bookmark = Bookmark(id: UUID(), itemId: itemId, seconds: seconds, name: name, createdAt: Date())
        return change { $0.append(bookmark) } ? bookmark : nil
    }

    func rename(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        change { all in
            guard let index = all.firstIndex(where: { $0.id == id }) else { return }
            all[index].name = String(name.prefix(200))
        }
    }

    func remove(_ id: UUID) {
        change { $0.removeAll { $0.id == id } }
    }

    /// What cannot be saved is not shown either: it would be gone at the next launch.
    @discardableResult
    private func change(_ edit: (inout [Bookmark]) -> Void) -> Bool {
        guard let file else { return false }
        var changed = all
        edit(&changed)
        do {
            try JSONEncoder().encode(changed).write(to: file, options: .atomic)
            all = changed
            return true
        } catch {
            logger.error("Could not save the bookmarks: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }
}

extension AppModel {
    /// Bookmark at the current position of the audiobook being played.
    func addBookmark() {
        guard let book = musicPlayback?.movie, book.isAudioBook, musicController.duration > 0 else { return }
        let controller = musicController
        let chapter = controller.chapters.count > 1
            ? controller.currentChapterIndex.flatMap { controller.chapters.indices.contains($0) ? controller.chapters[$0].title : nil } : nil
        bookmarks.add(itemId: book.id, seconds: controller.currentTime, name: chapter ?? book.displayTitle)
    }

    /// Parts of the book being played, in order.
    var playedBookParts: [Movie] {
        guard let book = musicPlayback?.movie, book.isAudioBook else { return [] }
        return musicQueue.contains { $0.id == book.id } ? musicQueue : [book]
    }

    func play(_ bookmark: Bookmark, of parts: [Movie]) {
        guard let index = parts.firstIndex(where: { $0.id == bookmark.itemId }) else { return }
        musicQueue = parts
        play(parts[index], startSeconds: bookmark.seconds)
    }
}
