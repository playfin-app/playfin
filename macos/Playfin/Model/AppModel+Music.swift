import Foundation

/// Queue of songs that starts again, or song that does.
enum MusicRepeat: String, CaseIterable {
    case off, all, one

    var label: String {
        switch self {
        case .off: tr("Off (repeat)")
        case .all: tr("Whole queue")
        case .one: tr("This song")
        }
    }

    /// Song after (or before) another one. Only the whole queue goes round.
    func neighbour(of id: String, in queue: [Movie], forward: Bool) -> Movie? {
        let next = forward ? PlaybackChooser.episode(after: id, in: queue) : PlaybackChooser.episode(before: id, in: queue)
        guard next == nil, self == .all, queue.count > 1, queue.contains(where: { $0.id == id }) else { return next }
        return forward ? queue.first : queue.last
    }
}

/// Music: repeat, mix chosen by the server, same volume for every song, lyrics.
extension AppModel {
    /// Audiobooks are never played again by themselves.
    var musicRepeat: MusicRepeat {
        get { MusicRepeat(rawValue: settings.values.musicRepeat) ?? .off }
        set {
            settings.values.musicRepeat = newValue.rawValue
            if let song = musicPlayback?.movie { findNeighbours(of: song) }
        }
    }

    /// Looks for the next and previous tracks in `musicQueue`.
    func findNeighbours(of song: Movie) {
        let mode = song.isMusicTrack ? musicRepeat : .off
        nextMusicTrack = mode.neighbour(of: song.id, in: musicQueue, forward: true)
        previousMusicTrack = mode.neighbour(of: song.id, in: musicQueue, forward: false)
    }

    /// End of a song that is to be heard again.
    var replaysMusicTrack: Bool {
        guard let song = musicPlayback?.movie, song.isMusicTrack else { return false }
        return musicRepeat == .one || (musicRepeat == .all && musicQueue.count <= 1)
    }

    /// Volume change (dB) of a song. The songs of an album keep the differences wanted between them.
    func volumeGain(of song: Movie) -> Double {
        guard settings.values.sameVolume, song.isMusicTrack else { return 0 }
        return measuredGain(of: song) ?? 0
    }

    /// Nil: the server gave no measure for the way this song is played (alone or with its album).
    func measuredGain(of song: Movie) -> Double? {
        let isAlbum = song.parentId != nil && musicQueue.count > 1 && musicQueue.allSatisfy { $0.parentId == song.parentId }
        // Older servers only give the gain of an album with the album itself.
        let album = song.albumNormalizationGain ?? song.parentId.flatMap { movie(id: $0)?.normalizationGain }
        guard song.normalizationGain != nil || (isAlbum && album != nil) else { return nil }
        return Double(normalizationGain(track: song.normalizationGain, album: album, playsAlbum: isAlbum))
    }

    /// Plays songs that go well with this one, chosen by the server.
    func playInstantMix(from song: Movie) {
        playMix(orSay: tr("The server found no songs that go with \"\(song.name)\".")) { try await $0.instantMix(itemId: song.id, limit: 100) }
    }

    /// Plays songs of a whole library at random, all artists together. `genre`: the one chosen in its filters.
    func playLibraryMix(libraryId: String, genre: String?) {
        playMix(orSay: tr("There are no songs here.")) { try await $0.randomSongs(libraryId: libraryId, genre: genre, limit: 200) }
    }

    private func playMix(orSay nothing: String, _ load: @escaping @MainActor (JellyfinClient) async throws -> [Movie]) {
        guard let client, !isServerUnreachable else {
            offlineAlertMessage = tr("A mix requires a connection to the Jellyfin server.")
            return
        }
        forgetPlayRequest()
        let request = playRequest
        Task {
            do {
                let songs = try await load(client).filter(\.isAudio)
                // Something else was started, or another profile opened, meanwhile.
                guard request == playRequest, self.client === client else { return }
                remember(songs, from: client)
                if songs.isEmpty { offlineAlertMessage = nothing } else { playAudioQueue(songs) }
            } catch {
                if isSessionExpired(error) { fail(error, for: client) }
                guard request == playRequest, self.client === client else { return }
                offlineAlertMessage = message(for: error)
            }
        }
    }

    /// Lyrics of a song. Nil if they could not be read.
    func lyrics(of song: Movie) async -> [LyricLine]? {
        if let known = lyricsCache[song.id] { return known }
        guard let client, !isServerUnreachable else { return nil }
        do {
            let lines = try await client.lyrics(itemId: song.id)
            if self.client === client { lyricsCache[song.id] = lines }
            return lines
        } catch {
            if isSessionExpired(error) { fail(error, for: client) }
            return nil
        }
    }
}
