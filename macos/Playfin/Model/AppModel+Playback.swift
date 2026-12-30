import Foundation
import os

/// A playback ready to start: everything the player needs.
struct Playback {
    let movie: Movie
    let url: String
    let httpHeader: String
    let startSeconds: Double
    let subtitles: [ExternalSubtitle]
    /// Tracks chosen on the detail page before playback (`nil`: the player chooses automatically).
    var initialTracks: TrackPreference?
}

/// Playback: starting, next episode, progress reports to the server.
extension AppModel {

    // MARK: Playback

    /// Universal playback: works for any item (movie, episode, audiobook, series, season,
    /// folder, author, album…). A directly playable item starts at once; otherwise we look for what to
    /// play inside (in progress, otherwise first unwatched, otherwise the first). All screens go through here.
    func play(_ item: Movie, fromStart: Bool = false, startSeconds: Double? = nil, tracks: TrackPreference? = nil) {
        // A downloaded item is always played from disk, whether the server is reachable or not.
        if downloads.localFile(for: item.id) != nil {
            startPlayback(item, fromStart: fromStart, startSeconds: startSeconds, tracks: tracks)
            return
        }
        if isServerUnreachable {
            offlineAlertMessage = "This media is not downloaded. Streaming requires a connection to the Jellyfin server."
            return
        }
        if item.isDirectlyPlayable {
            startPlayback(item, fromStart: fromStart, startSeconds: startSeconds, tracks: tracks)
            return
        }
        guard !isResolvingPlayback else { return }
        isResolvingPlayback = true
        Task {
            defer { isResolvingPlayback = false }
            if let target = await resolvePlayable(item) {
                startPlayback(target, fromStart: fromStart, startSeconds: startSeconds, tracks: tracks)
            } else {
                offlineAlertMessage = "Nothing to play in \"\(item.name)\"."
            }
        }
    }

    /// Natural end of a video: the next episode starts when auto-play is on.
    func playbackFinished() {
        guard settings.values.autoPlayNext, playback?.movie.itemType == "Episode" else { return }
        playUpNext()
    }

    /// Starts the next episode ("Play now" card, Next button, N key, or end of the episode).
    func playUpNext() {
        guard let next = upNext else { return }
        startPlayback(next, fromStart: false)
    }

    /// Starts the previous episode (Previous button and P key of the player).
    func playPreviousEpisode() {
        guard let previous = previousEpisode else { return }
        startPlayback(previous, fromStart: false)
    }

    /// Starts playing an ordered audio queue (album, artist discography, multi-part audiobook, or shuffled mix).
    /// Both music and audiobooks play inline in the bottom floating mini bar (expandable to full view).
    /// `fromStart`: "Restart" of a book, instead of resuming the part where it was stopped.
    func playAudioQueue(_ tracks: [Movie], startingAt index: Int = 0, shuffle: Bool = false, fromStart: Bool = false) {
        guard !tracks.isEmpty else { return }
        let ordered = shuffle ? tracks.shuffled() : tracks
        let clamped = shuffle ? 0 : min(max(index, 0), ordered.count - 1)
        let target = ordered[clamped]
        musicQueue = ordered
        startPlayback(target, fromStart: fromStart || target.isMusicTrack)
    }

    /// Stops inline audio playback and dismisses the bottom mini bar / expanded audio view.
    func stopMusic() {
        musicPlayback = nil
        isMusicPlayerExpanded = false
        nextMusicTrack = nil
        previousMusicTrack = nil
    }

    /// Advances to the next song or audiobook part in `musicQueue`.
    func playNextMusicTrack(fromStart: Bool? = nil) {
        guard let next = nextMusicTrack else { return }
        startPlayback(next, fromStart: fromStart ?? next.isMusicTrack)
    }

    /// Returns to the previous song or audiobook part in `musicQueue`.
    func playPreviousMusicTrack() {
        guard let previous = previousMusicTrack else { return }
        startPlayback(previous, fromStart: previous.isMusicTrack)
    }

    /// Jumps directly to a track or part selected in the Queue popover.
    func playMusicQueueItem(_ item: Movie) {
        startPlayback(item, fromStart: item.isMusicTrack)
    }

    /// Natural end of a song or audiobook part: advances automatically to the next item in `musicQueue`.
    func musicPlaybackFinished() {
        playNextMusicTrack(fromStart: true)
    }

    /// Looks for the next and previous tracks in `musicQueue` when a song starts.
    private func prepareMusicQueue(for song: Movie) {
        if !musicQueue.contains(where: { $0.id == song.id }) {
            if let siblings = audioSiblingsByItemId[song.id], siblings.contains(where: { $0.id == song.id }) {
                musicQueue = siblings
            } else {
                musicQueue = [song]
            }
        }
        nextMusicTrack = PlaybackChooser.episode(after: song.id, in: musicQueue)
        previousMusicTrack = PlaybackChooser.episode(before: song.id, in: musicQueue)
    }

    /// Looks for the next and previous episodes of the series as soon as a video starts.
    private func prepareUpNext(after movie: Movie) {
        upNext = nil
        previousEpisode = nil
        guard movie.itemType == "Episode", let seriesId = movie.seriesId, !seriesId.isEmpty else { return }
        let offline = downloads.downloadedItems()
            .filter { $0.seriesId == seriesId }
            .sorted { ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0) < ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0) }
        if isServerUnreachable || client == nil {
            upNext = PlaybackChooser.episode(after: movie.id, in: offline)
            previousEpisode = PlaybackChooser.episode(before: movie.id, in: offline)
            return
        }
        guard let client else { return }
        Task {
            let episodes = (try? await client.seriesEpisodes(seriesId: seriesId)) ?? offline
            guard playback?.movie.id == movie.id else { return } // the user changed meanwhile
            upNext = PlaybackChooser.episode(after: movie.id, in: episodes)
            previousEpisode = PlaybackChooser.episode(before: movie.id, in: episodes)
        }
    }

    /// Goes down into the series / container until it finds a playable item (4 levels at most).
    func resolvePlayable(_ item: Movie, depth: Int = 0) async -> Movie? {
        if item.isDirectlyPlayable { return item }
        guard depth < 4, let client else { return nil }
        let candidates: [Movie]
        if item.isSeries {
            candidates = (try? await client.seriesEpisodes(seriesId: item.id)) ?? []
        } else {
            // Seasons and music albums/playlists play in track order; other folders by name.
            let sort = (item.isSeason || item.isMusicAlbum) ? "ParentIndexNumber,IndexNumber,SortName" : "SortName"
            candidates = await children(of: item.id, sortBy: sort)
        }
        guard let next = PlaybackChooser.next(from: candidates) else { return nil }
        return await resolvePlayable(next, depth: depth + 1)
    }

    /// Starts playback immediately: audio items (music tracks and audiobooks) stay inline in the bottom
    /// floating mini bar, while video (movies and TV episodes) opens in the dedicated player window.
    private func startPlayback(
        _ movie: Movie,
        fromStart: Bool,
        startSeconds: Double? = nil,
        tracks: TrackPreference? = nil
    ) {
        if movie.isAudio {
            startMusicPlayback(movie, fromStart: fromStart, startSeconds: startSeconds)
            return
        }
        // Stop background audio before starting video so sound never overlaps.
        if musicPlayback != nil { stopMusic() }
        defer { prepareUpNext(after: movie) }
        // The list it was clicked in may hold an older position than the one reached offline.
        let resolvedStart = startSeconds ?? (fromStart ? 0.0 : downloads.withPendingPosition(movie).resumeSeconds)
        if let path = downloads.localFile(for: movie.id) {
            // Playing the downloaded file: no network, subtitles saved alongside.
            pendingSubtitles = []
            playbackSegments = []
            playback = Playback(
                movie: movie, url: path, httpHeader: "",
                startSeconds: resolvedStart, subtitles: downloads.localSubtitles(for: movie.id),
                initialTracks: tracks
            )
            if let client, !isServerUnreachable {
                Task {
                    let segments = await client.mediaSegments(itemId: movie.id)
                    if self.playback?.movie.id == movie.id { self.playbackSegments = segments }
                }
            }
            return
        }
        guard let client, let header = try? client.playbackHeader() else { return }

        pendingSubtitles = []
        playback = Playback(
            movie: movie,
            url: client.streamUrl(itemId: movie.id),
            httpHeader: header,
            startSeconds: resolvedStart,
            subtitles: [],
            initialTracks: tracks
        )

        playbackSegments = []
        Task {
            let segments = await client.mediaSegments(itemId: movie.id)
            if self.playback?.movie.id == movie.id { self.playbackSegments = segments }
        }

        // Fetches the subtitles in the background without blocking the video opening
        Task {
            let subs = (try? await client.externalSubtitles(itemId: movie.id)) ?? []
            if self.playback?.movie.id == movie.id, !subs.isEmpty {
                self.pendingSubtitles = subs
            }
        }
    }

    private func startMusicPlayback(_ song: Movie, fromStart: Bool, startSeconds: Double? = nil) {
        if playback != nil { playback = nil }
        let resolvedStart = startSeconds ?? (fromStart ? 0 : downloads.withPendingPosition(song).resumeSeconds)
        // Clicking another chapter of the audiobook already playing seeks immediately without reloading the stream.
        if let startSeconds, musicPlayback?.movie.id == song.id {
            musicController.seek(absolute: startSeconds)
            if musicController.isPaused { musicController.togglePlayPause() }
            return
        }
        defer { prepareMusicQueue(for: song) }
        if let path = downloads.localFile(for: song.id) {
            musicPlayback = Playback(
                movie: song, url: path, httpHeader: "",
                startSeconds: resolvedStart, subtitles: [],
                initialTracks: nil
            )
            return
        }
        guard let client, let header = try? client.playbackHeader() else { return }
        musicPlayback = Playback(
            movie: song,
            url: client.audioStreamUrl(itemId: song.id),
            httpHeader: header,
            startSeconds: resolvedStart,
            subtitles: [],
            initialTracks: nil
        )
    }

    func reportStart(_ movie: Movie, seconds: Double) {
        report(movie, kind: "start", ticks: ticks(seconds)) { client, ticks in
            try await client.reportPlaybackStart(itemId: movie.id, positionTicks: ticks)
        }
    }

    func reportProgress(_ movie: Movie, seconds: Double, isPaused: Bool) {
        report(movie, kind: "progress", ticks: ticks(seconds)) { client, ticks in
            try await client.reportPlaybackProgress(itemId: movie.id, positionTicks: ticks, isPaused: isPaused)
        }
    }

    func reportStopped(_ movie: Movie, seconds: Double) {
        report(movie, kind: "stopped", ticks: ticks(seconds)) { client, ticks in
            try await client.reportPlaybackStopped(itemId: movie.id, positionTicks: ticks)
        }
        deleteDownloadIfWatched(movie, seconds: seconds)
    }

    /// Sends a report to the server. Offline, or if the server cannot take it, it is kept and sent later; the app
    /// shows the position reached meanwhile.
    /// The reports leave one at a time, in order: with a player closed as soon as it opened, the start arrived after the
    /// stop and put the item back in progress.
    private func report(
        _ movie: Movie, kind: String, ticks: Int64,
        send: @escaping @MainActor (JellyfinClient, Int64) async throws -> Void
    ) {
        guard let client else { return }
        reportCount += 1
        let number = reportCount
        if isServerUnreachable {
            keepReport(movie, kind: kind, ticks: ticks, number: number)
            return
        }
        let previous = lastReport
        lastReport = Task {
            await previous?.value
            // A more recent report is already waiting behind this position.
            if kind == "progress", number != reportCount { return }
            do {
                try await send(client, ticks)
                guard self.client === client else { return }
                settledReports[movie.id] = max(number, settledReports[movie.id] ?? 0)
                downloads.discardReports(for: movie.id)
                if kind == "stopped" { Task { await refreshAfterPlayback(of: movie) } } // the next report does not wait for it
            } catch let error as JellyfinError {
                // Another profile was opened meanwhile: its downloads database is not the place for this report.
                guard self.client === client else { return }
                switch error {
                case .Network, .ServerUnreachable, .ServerError, .Unauthorized:
                    keepReport(movie, kind: kind, ticks: ticks, number: number)
                default:
                    break
                }
            } catch {}
        }
    }

    /// Keeps a report for later. A slow failure can arrive after a more recent report (sent or kept): it is then
    /// ignored, otherwise an old position would win.
    private func keepReport(_ movie: Movie, kind: String, ticks: Int64, number: Int) {
        guard number > settledReports[movie.id] ?? 0 else { return }
        settledReports[movie.id] = number
        downloads.queueReport(itemId: movie.id, kind: kind, ticks: ticks)
        guard kind == "stopped" else { return }
        let updated = downloads.withPendingPosition(self.movie(id: movie.id) ?? movie)
        replaceEverywhere(updated)
        if updated.isWatched { resume.removeAll { $0.id == movie.id } }
    }

    /// Once the server answers again: sends the reports made offline, then shows the home that takes them into account.
    func sendOfflineReports(_ client: JellyfinClient) async {
        let settled = await downloads.flushReports()
        guard !settled.isEmpty, self.client === client else { return }
        if let home = try? await client.home(), self.client === client { setHome(home) }
        // Watched elsewhere since: the server kept its own position, the app must not show ours any more.
        for id in settled {
            guard let fresh = try? await client.itemDetails(itemId: id), self.client === client else { continue }
            replaceEverywhere(fresh)
        }
    }

    /// After a playback: home (Resume, Up next) and the item played, without reloading everything.
    private func refreshAfterPlayback(of movie: Movie) async {
        guard let client else { return }
        await sendOfflineReports(client) // the server answers: those kept after a passing failure
        if let home = try? await client.home(), self.client === client { setHome(home) }
        if let fresh = try? await client.itemDetails(itemId: movie.id), self.client === client {
            replaceEverywhere(fresh)
        }
    }

    /// "Delete after watching" setting: a downloaded item watched to the end frees its space.
    private func deleteDownloadIfWatched(_ movie: Movie, seconds: Double) {
        guard settings.values.deleteAfterWatched, downloads.downloadedIds.contains(movie.id),
              isFinished(positionTicks: ticks(seconds), runTimeTicks: movie.runTimeTicks, itemType: movie.itemType) else { return }
        downloads.remove(movie.id)
    }

    func openDownloads(for client: JellyfinClient) {
        guard let session = client.sessionInfo() else { return }
        let serverName = profiles.first { $0.serverId == session.serverId }?.serverName ?? "Jellyfin"
        downloads.open(client: client, session: session, serverName: serverName, settings: settings.values)
        // Downloaded items open even without a server.
        remember(downloads.downloadedItems())
        settings.onChange = { [weak self] values in
            guard let self else { return }
            let name = self.activeProfile?.serverName ?? serverName
            self.downloads.apply(settings: values, serverName: name)
        }
    }
}

/// Jellyfin counts time in "ticks": 1 second = 10,000,000 ticks.
let ticksPerSecond = 10_000_000.0

/// Seconds -> ticks, bounded: a negative, NaN or infinite value must neither crash nor be sent to the server.
func ticks(_ seconds: Double) -> Int64 {
    guard !seconds.isNaN, seconds > 0 else { return 0 }
    return Int64(min(seconds * ticksPerSecond, Double(Int64.max / 2)))
}

/// Single rule to choose what to play in a list (episodes of a series, content of a folder or author):
/// the item in progress, otherwise the first unwatched, otherwise the first (everything watched: start over).
enum PlaybackChooser {
    /// The episode that follows `id` in the list (nil for the last one).
    static func episode(after id: String, in episodes: [Movie]) -> Movie? {
        guard let index = episodes.firstIndex(where: { $0.id == id }), index + 1 < episodes.count else { return nil }
        return episodes[index + 1]
    }

    /// The episode before `id` in the list (nil for the first one).
    static func episode(before id: String, in episodes: [Movie]) -> Movie? {
        guard let index = episodes.firstIndex(where: { $0.id == id }), index > 0 else { return nil }
        return episodes[index - 1]
    }

    static func next(from items: [Movie]) -> Movie? {
        items.first(where: \.isInProgress)
            ?? items.first(where: { !$0.isWatched })
            ?? items.first
    }
}
