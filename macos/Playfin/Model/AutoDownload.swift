import Foundation

/// Downloads the next episodes while one is being watched (setting, off at first).
enum AutoDownload {
    /// Watched for this long before anything is downloaded: opening an episode by mistake costs nothing.
    static let delay: Double = 120
    /// Space left free on the disk.
    static let reserve: Int64 = 10_000_000_000

    /// Among the `count` episodes that follow, those that are neither watched nor in the list of downloads.
    static func missing(after id: String, in episodes: [Movie], count: Int, listed: Set<String>) -> [Movie] {
        guard let index = episodes.firstIndex(where: { $0.id == id }) else { return [] }
        return episodes[(index + 1)...].prefix(count).filter { !$0.isWatched && !listed.contains($0.id) }
    }

    static func hasRoom(at folder: URL) -> Bool {
        // The folder may not exist yet: the closest one that does.
        var folder = folder
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 { folder.deleteLastPathComponent() }
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // The first one is 0 on the disks that do not know it (network, exFAT).
        let free = [values?.volumeAvailableCapacityForImportantUsage, values?.volumeAvailableCapacity.map(Int64.init)].compactMap { $0 }.max()
        return free.map { $0 > reserve } ?? true
    }
}

extension AppModel {
    /// Called by the reports of the player, every 10 seconds.
    func downloadNextEpisodes(after playback: Playback, seconds: Double, isExpensive: Bool = NetworkMonitor.shared.isExpensive) {
        let count = Int(settings.values.downloadNextEpisodes)
        guard count > 0, seconds - playback.startSeconds >= AutoDownload.delay, episodeFollowed != playback.movie.id,
              playback.movie.itemType == "Episode", let seriesId = playback.movie.seriesId, let client,
              downloads.canDownload, !isServerUnreachable, !isExpensive,
              // A lower quality was chosen: the connection has nothing to spare.
              streamingQuality == .original else { return }
        episodeFollowed = playback.movie.id
        let folder = settings.values.downloadFolder.isEmpty ? DownloadsModel.defaultRoot() : URL(fileURLWithPath: settings.values.downloadFolder)
        guard AutoDownload.hasRoom(at: folder) else { return }
        Task {
            guard let episodes = try? await client.seriesEpisodes(seriesId: seriesId) else {
                if episodeFollowed == playback.movie.id { episodeFollowed = nil } // at the next report
                return
            }
            guard self.client === client else { return }
            // One that the user deleted is not brought back.
            let next = AutoDownload.missing(after: playback.movie.id, in: episodes, count: count, listed: downloads.listedIds.union(autoDownloaded))
            autoDownloaded.formUnion(next.map(\.id))
            downloads.download(next)
        }
    }
}
