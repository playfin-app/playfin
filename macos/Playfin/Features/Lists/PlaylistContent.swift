import Observation
import SwiftUI

/// Content of the playlist on a page, and its changes. The list shows a change at once; the server gets them one at a
/// time, in order, because each place depends on the change before.
@MainActor
@Observable
final class PlaylistContent {
    /// A place in the list. The server gives the same identifier to an item present twice: its rank tells them apart.
    struct Row: Identifiable, Equatable {
        let entry: PlaylistEntry
        let occurrence: Int
        var id: String { "\(entry.entryId)#\(occurrence)" }

        static func == (a: Row, b: Row) -> Bool { a.id == b.id && a.entry.item == b.entry.item }

        static func rows(_ entries: [PlaylistEntry]) -> [Row] {
            var count: [String: Int] = [:]
            return entries.map { entry in
                let occurrence = count[entry.entryId, default: 0]
                count[entry.entryId] = occurrence + 1
                return Row(entry: entry, occurrence: occurrence)
            }
        }
    }

    private(set) var rows: [Row] = []
    private(set) var isLoading = true
    private(set) var hasFailed = false

    let playlistId: String
    @ObservationIgnored private var lastChange: Task<Void, Never>?
    /// Changes shown but not confirmed yet.
    @ObservationIgnored private(set) var pendingChanges = 0
    /// Readings are numbered: an answer older than the last change, or than an answer already shown, does not count.
    @ObservationIgnored private var lastReading = 0
    @ObservationIgnored private var oldestValidReading = 0
    /// Incremented when a change is refused: those made after it were counted on a list that does not exist.
    @ObservationIgnored private var round = 0

    init(playlistId: String) { self.playlistId = playlistId }

    var items: [Movie] { rows.map(\.entry.item) }

    /// Reads the list on the server. Its answer does not count if the user has changed the list meanwhile: it would bring
    /// back a title just removed. The last change reads the list again.
    func load(_ model: AppModel) async {
        guard pendingChanges == 0 else { return }
        lastReading += 1
        let reading = lastReading
        let entries = await model.playlistEntries(of: playlistId)
        guard !Task.isCancelled, reading >= oldestValidReading else { return }
        oldestValidReading = reading
        isLoading = false
        hasFailed = entries == nil
        if let entries { rows = Row.rows(entries) }
    }

    func move(from source: Int, to destination: Int, _ model: AppModel) {
        guard rows.indices.contains(source), rows.indices.contains(destination), source != destination else { return }
        let row = rows.remove(at: source)
        rows.insert(row, at: destination)
        change(model) { [playlistId] in
            try await $0.moveInPlaylist(playlistId: playlistId, entryId: row.entry.entryId, newIndex: UInt32(destination))
        }
    }

    func remove(_ row: Row, _ model: AppModel) {
        withAnimation(Theme.Motion.standard) { rows.removeAll { $0.id == row.id } }
        change(model) { [playlistId] in try await $0.removeFromPlaylist(playlistId: playlistId, entryIds: [row.entry.entryId]) }
    }

    /// Once the last change is done, the real list is read again: one may have been refused, and the server does not tell
    /// an item present twice apart.
    private func change(_ model: AppModel, _ work: @escaping @MainActor (JellyfinClient) async throws -> Void) {
        pendingChanges += 1
        oldestValidReading = lastReading + 1
        let previous = lastChange
        let round = round
        lastChange = Task {
            await previous?.value
            if round == self.round, let failure = await model.changeList(.playlist, work) {
                self.round += 1
                model.offlineAlertMessage = failure
            }
            pendingChanges -= 1
            await load(model)
        }
    }
}
