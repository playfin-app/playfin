import Foundation

/// Quality asked for in the player: the file as it is, or converted by the server when it is above a limit.
enum StreamingQuality: String, CaseIterable, Identifiable {
    case original, high, medium, low

    var id: String { rawValue }

    var label: String {
        switch self {
        case .original: tr("Original")
        case .high: "1080p"
        case .medium: "720p"
        case .low: "480p"
        }
    }

    var maxBitrate: UInt64? {
        switch self {
        case .original: nil
        case .high: 10_000_000
        case .medium: 4_000_000
        case .low: 1_500_000
        }
    }

    var maxWidth: UInt32? {
        switch self {
        case .original: nil
        case .high: 1920
        case .medium: 1280
        case .low: 854
        }
    }

    /// Line under the choice in the player.
    var explanation: String {
        guard let maxBitrate else { return tr("The file as it is, without a limit.") }
        let megabits = String(format: "%g", Double(maxBitrate) / 1_000_000)
        return tr("Up to \(megabits) Mbps: converted by the server if the file is heavier. For this video only.")
    }
}

/// A stream converted by the server.
struct Conversion: Equatable {
    /// Given back in the reports: they keep the conversion alive, the last one ends it.
    let sessionId: String
    let method: PlayMethod
    /// Sound tracks of the file (their `id` is their number in the file). The stream only holds the selected one:
    /// choosing another one asks for another stream.
    var audioTracks: [TrackItem]
    /// Chapters of the file: the stream has none.
    var chapters: [ChapterItem] = []
    /// False once the server was asked to redo everything, because the player did not read the copied picture either.
    let allowsCopy: Bool

    /// "Stream details" line.
    static func modeText(_ conversion: Conversion?) -> String {
        switch conversion?.method {
        case .none, .directPlay: tr("Direct play (raw stream, no conversion)")
        case .directStream: tr("Repackaged by the server (same picture)")
        case .transcode: tr("Converted by the server")
        }
    }
}

/// Why the player cannot play a video.
enum PlaybackProblem {
    case cannotOpen
    /// The file opened, but its picture (or its sound) is in a format the player does not know.
    case noPicture, noSound
}

/// Choices made for a converted stream (pure functions, tested). In direct play mpv does this by itself, from the
/// tracks of the file; a converted stream only has one sound track, and its subtitles come separately.
enum ConversionTracks {
    static func items(_ streams: [StreamInfo], type: String) -> [TrackItem] {
        streams.compactMap { stream in
            stream.index.map { index in
                TrackItem(
                    id: Int(index), type: type, title: stream.title ?? "", language: stream.language, isSelected: false,
                    codec: stream.codec, channels: stream.channels.map { Int($0) }, isDefault: stream.isDefault, isExternal: stream.isExternal
                )
            }
        }
    }

    /// Same names and numbers as those the player reads in a file.
    static func chapters(_ chapters: [ItemChapter]) -> [ChapterItem] {
        chapters.enumerated().map { index, chapter in
            let name = chapter.name?.trimmingCharacters(in: .whitespaces) ?? ""
            return ChapterItem(
                index: index, title: name.isEmpty ? tr("Chapter \(index + 1)") : name, timeSeconds: Double(chapter.startPositionTicks) / ticksPerSecond
            )
        }
    }

    /// Sound track: the one of the preference, otherwise the first preferred language the file has. Nil: the server's.
    static func audio(_ tracks: [TrackItem], preference: TrackPreference?, languages: [String]) -> Int? {
        if let preference, let id = TrackMemory.audioChoice(tracks, preference: preference) { return id }
        for language in languages {
            if let id = TrackMemory.audioChoice(tracks, preference: TrackPreference(audioLanguage: language)) { return id }
        }
        return nil
    }

    /// Subtitles when nothing was chosen: the first preferred language the file has, and none if the sound is already in
    /// it (same rule as `subs-with-matching-audio` in direct play).
    static func subtitles(_ tracks: [TrackItem], languages: [String], audioLanguage: String?) -> TrackPreference? {
        let available = Set(tracks.compactMap { TrackGrouping.languageCode($0.language) })
        guard let language = languages.first(where: available.contains),
              language != TrackGrouping.languageCode(audioLanguage) else { return nil }
        return TrackPreference(subtitleLanguage: language, subtitleKind: TrackKind.main.rawValue)
    }

    /// The choices made, with the default subtitles if they only concern the sound.
    static func complete(_ preference: TrackPreference?, with subtitles: TrackPreference?) -> TrackPreference? {
        guard var result = preference else { return subtitles }
        if result.subtitleLanguage == nil, !result.subtitlesOff {
            result.subtitleLanguage = subtitles?.subtitleLanguage
            result.subtitleKind = subtitles?.subtitleKind
        }
        return result
    }
}

/// Conversion by the server, for what cannot be played as it is: a format the player cannot read, or a connection too
/// slow for the file. Everything else stays in direct play.
extension AppModel {
    /// What to ask the server for.
    struct StreamRequest {
        var movie: Movie
        var versionId: String?
        var startSeconds: Double
        /// Tracks to keep (nil: those remembered for the series, otherwise the preferred languages).
        var tracks: TrackPreference?
        /// Sound track chosen by its number in the file.
        var audioIndex: Int?
        var allowDirectPlay = true
        var allowCopy = true
    }

    // MARK: From the player

    /// The player cannot play this video: asks the server for a version it can read. First with the picture kept (light
    /// for the server), then with everything converted. False: nothing more to try.
    func recover(from problem: PlaybackProblem, of failed: Playback, at seconds: Double) -> Bool {
        guard client != nil, !isServerUnreachable, playback?.url == failed.url, failed.conversion?.allowsCopy != false else { return false }
        logger.info("Playback problem, asking the server for a conversion")
        abandonedURL = failed.url
        if failed.conversion == nil { isFileUnreadable = true }
        // The file may have been replaced or deleted since its description was read.
        if problem == .cannotOpen, failed.conversion == nil { mediaVersionsCache[failed.movie.id] = nil }
        requestStream(StreamRequest(
            movie: failed.movie, versionId: failed.versionId, startSeconds: seconds, tracks: failed.initialTracks,
            audioIndex: failed.conversion?.audioTracks.first(where: \.isSelected)?.id,
            allowDirectPlay: false, allowCopy: failed.conversion == nil
        ), playerStopped: true)
        return true
    }

    /// Quality chosen in the player, from the current position. `tracks`: those being used.
    func changeQuality(_ quality: StreamingQuality, of current: Playback, at seconds: Double, tracks: TrackPreference) {
        guard quality != streamingQuality else { return }
        streamingQuality = quality
        // Chosen while the player waits for a conversion: there is no picture to go back to, and a conversion that has just
        // failed must not be asked for again.
        let isAbandoned = abandonedURL == current.url
        let copyFailed = isAbandoned && current.conversion != nil
        requestStream(StreamRequest(
            movie: current.movie, versionId: current.versionId, startSeconds: seconds, tracks: tracks,
            audioIndex: current.conversion?.audioTracks.first(where: \.isSelected)?.id,
            allowDirectPlay: !isFileUnreadable, allowCopy: !copyFailed && current.conversion?.allowsCopy != false
        ), playerStopped: isAbandoned)
    }

    /// Another sound track of a converted video: the stream only has one, the server prepares another stream.
    func changeConvertedAudio(to index: Int, of current: Playback, at seconds: Double, tracks: TrackPreference) {
        guard let conversion = current.conversion else { return }
        requestStream(StreamRequest(
            movie: current.movie, versionId: current.versionId, startSeconds: seconds, tracks: tracks, audioIndex: index,
            allowDirectPlay: false, allowCopy: conversion.allowsCopy
        ), playerStopped: abandonedURL == current.url)
    }

    // MARK: Request

    /// Asks the server, then starts the stream in place of the playback in progress. `playerStopped`: that playback
    /// already failed, there is nothing to go back to.
    private func requestStream(_ request: StreamRequest, playerStopped: Bool = false) {
        guard let client else { return }
        conversionTask?.cancel()
        isConverting = true
        conversionTask = Task {
            do {
                let next = try await stream(for: request, from: client)
                guard !Task.isCancelled, self.client === client else { return }
                isConverting = false
                playedQuality = streamingQuality
                // Another file than the unreadable one (deleted since): this one has not failed.
                if next.conversion == nil { isFileUnreadable = false }
                start(next, isNewItem: false)
            } catch {
                guard self.client === client else { return }
                // Before the cancellation: a refused session counts whatever happened meanwhile (pitfall 25).
                if isSessionExpired(error) {
                    fail(error, for: client)
                    return
                }
                // Another video was started, or the player closed: this answer no longer concerns anyone.
                guard !Task.isCancelled else { return }
                isConverting = false
                streamingQuality = playedQuality
                if playerStopped { playback = nil }
                offlineAlertMessage = Self.conversionMessage(for: error)
            }
        }
    }

    static func conversionMessage(for error: Error) -> String {
        switch error as? JellyfinError {
        case .Forbidden: tr("The server does not allow this account to convert videos.")
        case .Network, .ServerUnreachable: tr("The server could not be reached.")
        default: tr("This video could not be played, and the server has no other version of it to offer.")
        }
    }

    private func stream(for request: StreamRequest, from client: JellyfinClient) async throws -> Playback {
        let movie = request.movie
        let versions = await mediaVersions(for: movie.id)
        var versionId = request.versionId
        var allowDirectPlay = request.allowDirectPlay
        // The chosen file no longer exists: the default one instead, as it is.
        if versionId != nil, !versions.isEmpty, !versions.contains(where: { $0.id == versionId }) {
            versionId = nil
            allowDirectPlay = true
        }
        let version = versions.first { $0.id == versionId } ?? versions.first
        var audio = ConversionTracks.items(version?.info.audio ?? [], type: "audio")
        let remembered = movie.seriesId.flatMap { movie.itemType == "Episode" ? TrackMemory.load(seriesId: $0) : nil }
        let preference = request.tracks ?? remembered
        let system = PlayerOptions.systemLanguageCodes()
        let audioIndex = request.audioIndex ?? ConversionTracks.audio(
            audio, preference: preference,
            languages: TrackGrouping.preferredLanguages(setting: settings.values.audioLanguage, system: system)
        )
        async let chapters = fileChapters(of: movie, version: version, from: client)
        let answer = try await client.negotiatePlayback(request: ConversionRequest(
            // Not described (the server did not answer): still the file that was chosen.
            itemId: movie.id, sourceId: version?.id ?? versionId, audioIndex: audioIndex.map { Int32($0) },
            maxBitrate: streamingQuality.maxBitrate, maxWidth: streamingQuality.maxWidth,
            allowDirectPlay: allowDirectPlay, allowCopy: request.allowCopy
        ))
        let header = try client.playbackHeader()
        if answer.method == .directPlay {
            return Playback(
                movie: movie, url: client.streamUrl(itemId: movie.id, sourceId: versionId), httpHeader: header,
                startSeconds: request.startSeconds, subtitles: [], initialTracks: request.tracks, versionId: versionId
            )
        }
        let selected = answer.audioIndex.map { Int($0) }
        for position in audio.indices { audio[position].isSelected = audio[position].id == selected }
        let subtitleDefault = ConversionTracks.subtitles(
            ConversionTracks.items(version?.info.subtitles ?? [], type: "sub"),
            languages: TrackGrouping.preferredLanguages(setting: settings.values.subtitleLanguage, system: system),
            audioLanguage: audio.first(where: \.isSelected)?.language
        )
        return Playback(
            movie: movie, url: answer.url, httpHeader: header, startSeconds: request.startSeconds, subtitles: answer.subtitles,
            initialTracks: ConversionTracks.complete(preference, with: subtitleDefault), versionId: versionId,
            conversion: Conversion(
                sessionId: answer.sessionId, method: answer.method, audioTracks: audio, chapters: await chapters, allowsCopy: request.allowCopy
            )
        )
    }

    /// Chapters of the file as the server knows them. In direct play the player reads them in the file; a converted
    /// stream has none.
    private func fileChapters(of movie: Movie, version: MediaVersion?, from client: JellyfinClient) async -> [ChapterItem] {
        var chapters = (try? await client.chapters(itemId: version?.id ?? movie.id)) ?? []
        // Some servers only give them with the item itself. Another cut would not have them at the same times.
        if chapters.isEmpty, let version, version.id != movie.id, version.runTimeTicks == nil || version.runTimeTicks == movie.runTimeTicks {
            chapters = (try? await client.chapters(itemId: movie.id)) ?? []
        }
        return ConversionTracks.chapters(chapters)
    }

    /// The conversion is over (player closed, other video, other quality). The stop report already ends it; this is for a
    /// stream that never started, which has no report.
    func endConversion(_ conversion: Conversion) {
        guard let client else { return }
        Task {
            // The player is still closing its connection: stopped at once, a last request would start it again.
            try? await Task.sleep(for: .seconds(1))
            await client.stopConversion(sessionId: conversion.sessionId)
        }
    }
}
