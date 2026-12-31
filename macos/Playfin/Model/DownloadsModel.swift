import Foundation
import Observation
import os

/// Downloads of the open profile: queue, progress (read at most 4 times per second), items available
/// offline and pending playback reports. The work (HTTP, files, database) is done by the core.
@MainActor
@Observable
final class DownloadsModel {
    private(set) var items: [DownloadInfo] = []
    /// Complete items: badge on posters, playback from disk.
    private(set) var downloadedIds: Set<String> = []
    /// Saved images of the downloaded items: identifier → (type → path).
    private(set) var localAssets: [String: [String: String]] = [:]
    /// Size of the complete files.
    private(set) var completedSizes: [String: UInt64] = [:]
    /// Their records, read once: in the database, they are texts to decode.
    @ObservationIgnored private var completedItems: [Movie] = []
    /// Does the administrator allow downloads for this account?
    private(set) var canDownload = true
    private(set) var usedBytes: UInt64 = 0
    /// Items in the list, whatever their state, and the number still to download. Kept apart from `items`
    /// (which changes with each progress read): the posters and the sidebar read these, and are only
    /// redrawn when the list changes, not 4 times per second during a download.
    private(set) var listedIds: Set<String> = []
    private(set) var activeCount = 0
    /// Where the items watched without a server were stopped (ticks), until the server receives it: more recent than
    /// what the caches and the server say.
    @ObservationIgnored private(set) var pendingPositions: [String: Int64] = [:]

    @ObservationIgnored private(set) var manager: DownloadManager?
    @ObservationIgnored private var managers: [String: DownloadManager] = [:]
    /// The open profile (see `SessionStore.accountKey`).
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "com.playfin.app", category: "Downloads")

    func info(for itemId: String) -> DownloadInfo? { items.first { $0.itemId == itemId } }

    /// Default root folder: ~/Movies/Playfin, changeable in the settings.
    static func defaultRoot() -> URL {
        if AppPaths.isRunningTests { return AppPaths.testRoot.appendingPathComponent("Downloads", isDirectory: true) }
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
        return movies.appendingPathComponent("Playfin", isDirectory: true)
    }

    static func downloadSettings(from settings: AppSettings, serverName: String) -> DownloadSettings {
        DownloadSettings(
            root: settings.downloadFolder.isEmpty ? defaultRoot().path : settings.downloadFolder,
            serverName: serverName.isEmpty ? "Jellyfin" : serverName,
            connections: settings.downloadConnections,
            maxConcurrent: settings.downloadConcurrent,
            bandwidthLimitKbps: settings.downloadBandwidthKbps,
            retryAttempts: settings.downloadRetries,
            retryBaseDelayMs: 1000,
            subtitleMode: settings.downloadSubtitles,
            preferredLanguages: TrackGrouping.preferredLanguages(
                setting: settings.subtitleLanguage, system: PlayerOptions.systemLanguageCodes()
            )
        )
    }

    /// Opens (or finds again) the profile's manager: one profile = one database. Downloads of another profile
    /// continue in the background and reappear when one comes back.
    func open(client: JellyfinClient, session: SessionInfo, serverName: String, settings: AppSettings) {
        let key = SessionStore.accountKey(serverId: session.serverId, userId: session.userId)
        account = key
        let safe = key.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
        let dir = AppPaths.supportDirectory.appendingPathComponent("downloads/\(String(safe))", isDirectory: true)
        if let existing = managers[key] {
            manager = existing
            // The session it was created with may be signed out, or at an old address.
            existing.setClient(client: client)
            apply(settings: settings, serverName: serverName)
        } else {
            do {
                let created = try DownloadManager(
                    client: client, dbDir: dir.path,
                    settings: Self.downloadSettings(from: settings, serverName: serverName)
                )
                managers[key] = created
                manager = created
                Task { await created.resumeAll() }
            } catch {
                logger.error("Downloads unavailable: \(error.localizedDescription, privacy: .private)")
                manager = nil
            }
        }
        refresh()
        readPendingPositions()
        let opened = manager
        Task { [weak self] in
            guard let allowed = try? await client.canDownload(), let self, self.manager === opened else { return }
            self.canDownload = allowed
        }
    }

    func close() {
        pollTask?.cancel()
        pollTask = nil
        manager = nil
        account = nil
        canDownload = true
        pendingPositions = [:]
        items = []
        listedIds = []
        activeCount = 0
        downloadedIds = []
        localAssets = [:]
        completedSizes = [:]
        completedItems = []
        usedBytes = 0
    }

    func apply(settings: AppSettings, serverName: String) {
        guard let manager else { return }
        let values = Self.downloadSettings(from: settings, serverName: serverName)
        Task { await manager.updateSettings(settings: values) }
    }

    /// Reads the state again. As long as a download is active, reads 4 times per second (no more).
    func refresh() {
        guard let manager else { return }
        let snapshot = manager.snapshot()
        if snapshot != items { items = snapshot }
        let listed = Set(snapshot.map(\.itemId))
        if listed != listedIds { listedIds = listed }
        let active = snapshot.filter { $0.state == .downloading || $0.state == .queued }.count
        if active != activeCount { activeCount = active }
        let done = snapshot.filter { $0.state == .completed }
        let completed = Set(done.map(\.itemId))
        if completed != downloadedIds {
            completedItems = manager.downloadedItems()
            completedSizes = Dictionary(done.map { ($0.itemId, $0.totalBytes) }) { first, _ in first }
            downloadedIds = completed
            var assets: [String: [String: String]] = [:]
            for id in completed {
                var kinds: [String: String] = [:]
                for kind in ["poster", "backdrop", "thumb"] {
                    if let path = manager.localAsset(itemId: id, kind: kind) { kinds[kind] = path }
                }
                assets[id] = kinds
            }
            localAssets = assets
            usedBytes = manager.usedBytes()
        }
        let busy = snapshot.contains { $0.state == .downloading || $0.state == .queued }
        if busy, pollTask == nil {
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self else { return }
                    self.refresh()
                    if !self.items.contains(where: { $0.state == .downloading || $0.state == .queued }) {
                        self.pollTask = nil
                        return
                    }
                }
            }
        }
    }

    // MARK: Actions

    /// `version`: the file chosen on the page of the item. Without one, the last file chosen for it, if any.
    func download(_ items: [Movie], version: String? = nil) {
        guard let manager, !items.isEmpty else { return }
        let choices = items.map { (item: $0, version: version ?? VersionMemory.load(itemId: $0.id, account: account)) }
        Task {
            _ = try? await manager.enqueue(items: choices.filter { $0.version == nil }.map(\.item))
            for case (let item, let version?) in choices {
                _ = try? await manager.enqueueVersion(item: item, sourceId: version)
            }
            refresh()
        }
    }

    /// File downloaded for an item (nil: its own one).
    func chosenVersion(of itemId: String) -> String? { manager?.chosenSource(itemId: itemId) }

    /// Is this file of the item the downloaded one? An item's own file has the identifier of the item.
    func isDownloaded(version: String?, of itemId: String) -> Bool {
        downloadedIds.contains(itemId) && version == (chosenVersion(of: itemId) ?? itemId)
    }

    func downloadSeries(_ seriesId: String, seasonId: String? = nil) {
        guard let manager else { return }
        Task {
            _ = try? await manager.enqueueSeries(seriesId: seriesId, seasonId: seasonId)
            refresh()
        }
    }

    func pause(_ id: String) { run { await $0.pause(itemId: id) } }
    func resume(_ id: String) { run { await $0.resume(itemId: id) } }
    func retry(_ id: String) { run { await $0.retry(itemId: id) } }
    func remove(_ id: String) { run { await $0.remove(itemId: id) } }
    func move(_ id: String, to index: Int) { run { await $0.moveTo(itemId: id, index: UInt32(max(0, index))) } }

    private func run(_ action: @escaping @Sendable (DownloadManager) async -> Void) {
        guard let manager else { return }
        Task {
            await action(manager)
            refresh()
        }
    }

    // MARK: Offline playback

    func localFile(for itemId: String) -> String? {
        guard downloadedIds.contains(itemId) else { return nil }
        return manager?.localFile(itemId: itemId)
    }

    func localSubtitles(for itemId: String) -> [ExternalSubtitle] {
        manager?.localSubtitles(itemId: itemId) ?? []
    }

    func downloadedItems() -> [Movie] { completedItems.map(withPendingPosition) }

    func downloadedItem(_ id: String) -> Movie? { completedItems.first { $0.id == id }.map(withPendingPosition) }

    func queueReport(itemId: String, kind: String, ticks: Int64) {
        guard let manager else { return }
        manager.queueReport(itemId: itemId, kind: kind, positionTicks: ticks)
        pendingPositions[itemId] = ticks
    }

    /// The server has received something more recent for this item: its pending reports no longer count.
    func discardReports(for itemId: String) {
        guard pendingPositions.removeValue(forKey: itemId) != nil else { return }
        manager?.discardReports(itemId: itemId)
    }

    /// Sends the reports made offline (conflict rule applied by the core). Returns the items whose position is now the
    /// server's: updated with ours, or watched elsewhere since.
    func flushReports() async -> [String] {
        guard let manager, manager.pendingReportCount() > 0 else { return [] }
        let before = manager.pendingPositions().map(\.itemId)
        do {
            let sent = try await manager.flushReports()
            logger.info("Offline reports sent: \(sent)")
        } catch {
            logger.error("Offline reports not sent: \(error.localizedDescription, privacy: .private)")
        }
        guard self.manager === manager else { return [] }
        readPendingPositions()
        return before.filter { pendingPositions[$0] == nil }
    }

    private func readPendingPositions() {
        let pending = manager?.pendingPositions() ?? []
        pendingPositions = Dictionary(pending.map { ($0.itemId, $0.positionTicks) }, uniquingKeysWith: { _, last in last })
    }

    /// The item at the position reached without a server, if there is one.
    func withPendingPosition(_ item: Movie) -> Movie {
        guard let ticks = pendingPositions[item.id] else { return item }
        return item.stopped(atTicks: ticks)
    }
}

/// Order of the downloads that have not started (pure functions, tested).
enum DownloadQueue {
    static func waiting(in items: [DownloadInfo]) -> [DownloadInfo] {
        items.filter { $0.state == .queued || $0.state == .paused }
    }

    /// New place in the whole list of a waiting item moved one step up (-1) or down (1): the place of its waiting
    /// neighbour. The list also holds finished downloads: one step in it could change nothing on screen.
    static func index(of itemId: String, movedBy offset: Int, in items: [DownloadInfo]) -> Int? {
        let queue = waiting(in: items)
        guard let place = queue.firstIndex(where: { $0.itemId == itemId }), queue.indices.contains(place + offset) else { return nil }
        return items.firstIndex { $0.itemId == queue[place + offset].itemId }
    }
}

extension DownloadInfo {
    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(downloadedBytes) / Double(totalBytes))
    }
}
