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
    /// File played, for an item that has several (`nil`: the default one).
    var versionId: String?
    /// Stream converted by the server (`nil`: the file as it is).
    var conversion: Conversion?
    /// Opened for a group, which then says when to start (see `WatchTogether`).
    var startsPaused = false
    /// Volume change of a song (dB), to hear them all at the same level.
    var volumeGain: Double = 0

    /// What the reports tell the server: it keeps one position per file, and a conversion alive as long as it is watched.
    var target: PlaybackTarget {
        PlaybackTarget(
            itemId: movie.id, sourceId: versionId, sessionId: conversion?.sessionId, method: conversion?.method ?? .directPlay
        )
    }

    /// The file, whatever the way it is played: another version has its own chapters and its own subtitle delay.
    var fileKey: String { [movie.id, versionId ?? ""].joined(separator: "/") }

    /// Played from the server (and not from a downloaded file).
    var isStreamed: Bool { url.hasPrefix("http") }
}

/// Playback: starting, next episode, progress reports to the server.
extension AppModel {

    // MARK: Playback

    /// Universal playback: works for any item (movie, episode, audiobook, series, season,
    /// folder, author, album…). A directly playable item starts at once; otherwise we look for what to
    /// play inside (in progress, otherwise first unwatched, otherwise the first). All screens go through here.
    /// `version`: the file chosen on the page of the item, if it has several. `queue`: the videos of the list it is played
    /// from (see `playList`).
    func play(
        _ item: Movie, fromStart: Bool = false, startSeconds: Double? = nil, tracks: TrackPreference? = nil, version: String? = nil,
        queue: [Movie] = []
    ) {
        startedAlone = 0
        // A downloaded item is always played from disk, whether the server is reachable or not.
        if downloads.localFile(for: item.id) != nil {
            videoQueue = queue
            startPlayback(item, fromStart: fromStart, startSeconds: startSeconds, tracks: tracks, version: version)
            return
        }
        if isServerUnreachable {
            offlineAlertMessage = tr("This media is not downloaded. Streaming requires a connection to the Jellyfin server.")
            return
        }
        if item.isDirectlyPlayable {
            videoQueue = queue
            startPlayback(item, fromStart: fromStart, startSeconds: startSeconds, tracks: tracks, version: version)
            return
        }
        guard !isResolvingPlayback else { return }
        isResolvingPlayback = true
        playRequest += 1
        let request = playRequest
        Task {
            // Another video was started, or another profile opened, while the server was answering: nothing to start.
            if item.isPlaylist {
                let entries = await playlistEntries(of: item.id)
                guard request == playRequest else { return }
                isResolvingPlayback = false
                guard let items = entries?.map(\.item) else {
                    offlineAlertMessage = tr("The content of \"\(item.name)\" could not be read.")
                    return
                }
                // In its order, and one after the other: from the item in progress, otherwise the first unwatched.
                let next = PlaybackChooser.next(from: items.filter { $0.isDirectlyPlayable && !$0.isAudio })
                playList(items, startingAt: items.firstIndex { $0.id == next?.id } ?? 0)
                return
            }
            let target = await resolvePlayable(item)
            guard request == playRequest else { return }
            isResolvingPlayback = false
            if let target {
                videoQueue = []
                startPlayback(target, fromStart: fromStart, startSeconds: startSeconds, tracks: tracks)
            } else {
                offlineAlertMessage = tr("Nothing to play in \"\(item.name)\".")
            }
        }
    }

    /// Natural end of a video: the next episode, or the next video of the list, starts when auto-play is on.
    func playbackFinished() {
        if stopsHere(videoController) {
            // The others go on without someone who falls asleep.
            together.leave()
            return
        }
        if together.isActive {
            if settings.values.autoPlayNext { together.changeItem(forward: true) }
            return
        }
        guard goesOnAutomatically, upNext != nil else { return }
        if StillWatching.mustAsk(startedAlone: startedAlone, limit: settings.values.askStillWatchingAfter) {
            isAskingStillWatching = true
            return
        }
        startedAlone += 1
        playUpNext()
    }

    /// The sleep timer ends with this item, or has just ended: the sound was going down when the item finished.
    private func stopsHere(_ controller: PlayerController?) -> Bool {
        let wasFading = controller?.isFadingOut == true
        if wasFading { controller?.stopFade() }
        return sleepTimer.itemFinished() || wasFading
    }

    /// The mouse, a key or a button of the player: someone is watching.
    func userIsWatching() {
        startedAlone = 0
        videoController?.cancelFade()
    }

    /// A command of the player, wherever it comes from (window, menu bar, media keys): someone is watching. True: it was the
    /// answer to "Are you still watching?", there is nothing else to do. `goesOn`: play, pause or next.
    func isAnswer(goesOn: Bool) -> Bool {
        userIsWatching()
        guard isAskingStillWatching, goesOn else { return false }
        continueWatching()
        return true
    }

    /// From the menu bar. `goesOn`: see `isAnswer`.
    func command(goesOn: Bool, _ action: (PlayerController) -> Void) {
        guard let videoController, !isAnswer(goesOn: goesOn) else { return }
        action(videoController)
    }

    /// Saves the picture on screen, from the menu bar.
    func takePicture(withSubtitles: Bool) {
        guard let movie = playback?.movie else { return }
        videoController?.capture(title: movie.captureTitle, withSubtitles: withSubtitles)
    }

    /// The server only looks for the subtitles of films and episodes, for the accounts allowed to.
    var playerSubtitleSearch: SubtitleSearchAccess { playback?.isStreamed == true ? subtitleSearchAccess(for: playback?.movie) : .unavailable }

    /// Answer to "Are you still watching?".
    func continueWatching() {
        startedAlone = 0
        isAskingStillWatching = false
        playUpNext()
    }

    /// Starts the next episode ("Play now" card, Next button, N key, or end of the episode).
    func playUpNext() {
        if together.isActive, together.hasNext { together.changeItem(forward: true); return }
        guard let next = upNext else { return }
        startPlayback(next, fromStart: false)
    }

    /// Starts the previous episode (Previous button and P key of the player).
    func playPreviousEpisode() {
        if together.isActive, together.hasPrevious { together.changeItem(forward: false); return }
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
        // Kept for the next music: nothing of this one must show meanwhile.
        musicController.resetForNewItem()
        musicController.isPaused = false
        if playback == nil { sleepTimer.cancel() }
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
        guard !stopsHere(musicController) else { return }
        if replaysMusicTrack { musicController.engine?.replay(from: 0); return }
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
        findNeighbours(of: song)
    }

    /// Looks for the next and previous episodes of the series as soon as a video starts.
    private func prepareUpNext(after movie: Movie) {
        upNext = nil
        previousEpisode = nil
        if together.isActive { showGroupNeighbours(); return }
        // From a list: its order, not the one of the series.
        if videoQueue.contains(where: { $0.id == movie.id }) {
            let queue = isServerUnreachable
                ? videoQueue.filter { $0.id == movie.id || downloads.localFile(for: $0.id) != nil } : videoQueue
            upNext = PlaybackChooser.episode(after: movie.id, in: queue)
            previousEpisode = PlaybackChooser.episode(before: movie.id, in: queue)
            return
        }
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

    /// In a group, the videos around are those of its queue, the same for everyone.
    func showGroupNeighbours() {
        guard together.isActive, let current = playback?.movie.id else { return }
        Task {
            let (next, previous) = (await together.neighbour(forward: true), await together.neighbour(forward: false))
            guard together.isActive, playback?.movie.id == current else { return }
            (upNext, previousEpisode) = (next, previous)
        }
    }

    /// The video stays open: what follows it is no longer the queue of the group.
    func groupEnded() {
        guard let playback else { return }
        prepareUpNext(after: playback.movie)
    }

    /// The group plays this video: opened, and paused until everyone has it.
    func openForGroup(_ movie: Movie, at seconds: Double) {
        remember([movie])
        videoQueue = []
        startPlayback(movie, fromStart: false, startSeconds: seconds, isForGroup: true)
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
        tracks: TrackPreference? = nil,
        version: String? = nil,
        isForGroup: Bool = false
    ) {
        forgetPlayRequest()
        // In a group, a video chosen by someone is played for everyone.
        // Without the server, there is no group any more: a downloaded one plays here.
        if together.group != nil, isServerUnreachable { together.leave() }
        if together.group != nil, !movie.isAudio, !isForGroup {
            together.play(movie, at: startSeconds ?? (fromStart ? 0 : atKnownPlace(movie).resumeSeconds))
            return
        }
        if movie.isAudio {
            startMusicPlayback(movie, fromStart: fromStart, startSeconds: startSeconds)
            return
        }
        cancelStreamRequest()
        // Stop background audio before starting video so sound never overlaps.
        if musicPlayback != nil { stopMusic() }
        // The list it was clicked in may hold an older position than the one reached offline.
        let resolvedStart = startSeconds ?? (fromStart ? 0.0 : atKnownPlace(movie).resumeSeconds)
        // The position does not depend on the file: the server gives the one of the file watched last.
        let versionId = playedVersion(of: movie.id, chosen: version)
        // Another file than the downloaded one was asked for: it is streamed, unless the server is unreachable.
        let wantsLocalFile = version == nil || isServerUnreachable || downloads.isDownloaded(version: version, of: movie.id)
        if wantsLocalFile, let path = downloads.localFile(for: movie.id) {
            // Playing the downloaded file: no network, subtitles saved alongside.
            start(Playback(
                movie: movie, url: path, httpHeader: "",
                startSeconds: resolvedStart, subtitles: downloads.localSubtitles(for: movie.id),
                initialTracks: tracks, versionId: downloads.chosenVersion(of: movie.id), startsPaused: isForGroup
            ), isNewItem: true)
            return
        }
        guard let client, let header = try? client.playbackHeader() else {
            prepareUpNext(after: movie)
            return
        }
        start(Playback(
            movie: movie,
            url: client.streamUrl(itemId: movie.id, sourceId: versionId),
            httpHeader: header,
            startSeconds: resolvedStart,
            subtitles: [],
            initialTracks: tracks,
            versionId: versionId,
            startsPaused: isForGroup
        ), isNewItem: true)
    }

    /// What was being looked for (first episode of a series, content of a playlist) no longer has to start.
    func forgetPlayRequest() {
        playRequest += 1
        isResolvingPlayback = false
    }

    /// Gives a playback to the player. `isNewItem` false: the same video in another form (quality, conversion), from
    /// where it was.
    func start(_ next: Playback, isNewItem: Bool) {
        pendingSubtitles = []
        if isNewItem {
            playbackSegments = []
            // A quality is chosen for one video: kept, it was easily forgotten and spoiled the following ones.
            streamingQuality = .original
            playedQuality = .original
            isFileUnreadable = false
            isAskingStillWatching = false
        }
        abandonedURL = nil
        playback = next
        if isNewItem {
            loadPlaybackExtras(of: next.movie)
            prepareUpNext(after: next.movie)
        }
        // Fetches the subtitles in the background without blocking the video opening. Those of a downloaded file are
        // saved with it, those of a conversion came with its address.
        guard next.isStreamed, next.conversion == nil, let client else { return }
        Task {
            let subs = (try? await client.externalSubtitles(itemId: next.movie.id, sourceId: next.versionId)) ?? []
            if self.playback?.url == next.url, !subs.isEmpty {
                self.pendingSubtitles = subs
            }
        }
    }

    /// What the server knows besides the video: intro and credits, pictures of the seek bar. The video opens without
    /// waiting for them, and plays the same without them.
    private func loadPlaybackExtras(of movie: Movie) {
        trickplay.reset()
        guard let client, !isServerUnreachable else { return }
        // A version has its own intro, credits and pictures: an extended cut is not cut at the same times.
        let versionId = playback?.versionId
        let isCurrent = { [weak self] in
            self?.client === client && self?.playback?.movie.id == movie.id && self?.playback?.versionId == versionId
        }
        Task {
            let segments = await client.mediaSegments(itemId: versionId ?? movie.id)
            if isCurrent() { self.playbackSegments = segments }
        }
        Task {
            guard let info = await client.trickplay(itemId: movie.id, sourceId: versionId), isCurrent() else { return }
            trickplay.start(info) { info, sheet in try? await client.trickplaySheet(info: info, sheet: sheet) }
        }
    }

    private func startMusicPlayback(_ song: Movie, fromStart: Bool, startSeconds: Double? = nil) {
        if playback != nil { playback = nil }
        let resolvedStart = startSeconds ?? (fromStart ? 0 : atKnownPlace(song).resumeSeconds)
        prepareMusicQueue(for: song)
        // Already open (another chapter, a bookmark, the first song of a mix made from it): not loaded again.
        if musicPlayback?.movie.id == song.id {
            let gain = volumeGain(of: song)
            musicPlayback?.volumeGain = gain
            musicController.engine?.setVolumeGain(gain)
            musicController.playAgain(from: startSeconds ?? (fromStart ? 0 : nil))
            if musicController.engine != nil { return } // otherwise its player is still being made: it will start there
        }
        if let path = downloads.localFile(for: song.id) {
            musicPlayback = Playback(
                movie: song, url: path, httpHeader: "",
                startSeconds: resolvedStart, subtitles: [],
                initialTracks: nil, volumeGain: volumeGain(of: song)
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
            initialTracks: nil,
            volumeGain: volumeGain(of: song)
        )
    }

    func reportStart(_ playback: Playback, seconds: Double) {
        report(playback.movie, kind: "start", ticks: ticks(seconds)) { client, ticks in
            try await client.reportPlaybackStart(target: playback.target, positionTicks: ticks)
        }
    }

    func reportProgress(_ playback: Playback, seconds: Double, isPaused: Bool) {
        if !isPaused { downloadNextEpisodes(after: playback, seconds: seconds) }
        report(playback.movie, kind: "progress", ticks: ticks(seconds)) { client, ticks in
            try await client.reportPlaybackProgress(target: playback.target, positionTicks: ticks, isPaused: isPaused)
        }
    }

    /// `owner`: the session that was playing. When another profile is opened, the player closes after it: the position still
    /// goes to the one who was watching.
    func reportStopped(_ playback: Playback, seconds: Double, to owner: JellyfinClient? = nil) {
        if let owner, owner !== client {
            let previous = lastReport
            Task {
                await previous?.value
                try? await owner.reportPlaybackStopped(target: playback.target, positionTicks: ticks(seconds))
            }
            return
        }
        report(playback.movie, kind: "stopped", ticks: ticks(seconds)) { client, ticks in
            try await client.reportPlaybackStopped(target: playback.target, positionTicks: ticks)
        }
        deleteDownloadIfWatched(playback.movie, seconds: seconds)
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
        if movie.isAudioBook { bookPlaces.reached(ticks, in: movie, wasWatched: self.movie(id: movie.id)?.isWatched ?? movie.isWatched) }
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
        let updated = atKnownPlace(self.movie(id: movie.id) ?? movie)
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
