import Foundation

extension Movie {
    /// Tag of the image shown for this item (the series' for an episode), nil if unknown.
    func imageTag(_ kind: ImageKind) -> String? {
        let usesSeries = kind != .logo && !isSeries && !(seriesId ?? "").isEmpty
        switch kind {
        case .primary:
            return usesSeries ? seriesPrimaryImageTag : imageTags.first { $0.kind == "Primary" }?.tag
        case .backdrop:
            return (usesSeries ? parentBackdropImageTags : backdropImageTags).first
        case .logo:
            return imageTags.first { $0.kind == "Logo" }?.tag
        }
    }

    /// Resume position, in seconds (0 if the movie is not started or already watched).
    var resumeSeconds: Double {
        guard userData?.played != true else { return 0 }
        return ResumeRule.startSeconds(
            positionTicks: userData?.playbackPositionTicks ?? 0, runTimeTicks: runTimeTicks, itemType: itemType
        )
    }

    /// Raw position saved on the server, even if the movie was marked as watched.
    var rawPlaybackSeconds: Double {
        Double(userData?.playbackPositionTicks ?? 0) / ticksPerSecond
    }

    /// The item as it is after being stopped at `ticks`: in progress, or watched when it was finished.
    func stopped(atTicks ticks: Int64) -> Movie {
        let finished = isFinished(positionTicks: ticks, runTimeTicks: runTimeTicks, itemType: itemType)
        var updated = self
        updated.userData = UserData(
            playbackPositionTicks: finished ? 0 : ticks,
            played: finished,
            playedPercentage: finished ? nil : runTimeTicks.flatMap { $0 > 0 ? Double(ticks) / Double($0) * 100 : nil },
            isFavorite: isFavorite
        )
        return updated
    }

    /// Tells whether the movie is currently started but not finished.
    var isInProgress: Bool {
        resumeSeconds > 0 && userData?.played != true
    }

    /// Tells whether the movie was marked as watched.
    var isWatched: Bool {
        userData?.played == true
    }

    /// In the user's favourites (heart).
    var isFavorite: Bool {
        userData?.isFavorite == true
    }

    /// "Mark as unwatched" is offered: watched, or started (even a few minutes), or a series partly watched.
    var canMarkUnwatched: Bool {
        isWatched || (userData?.playbackPositionTicks ?? 0) > 0 || (userData?.playedPercentage ?? 0) > 0
    }

    /// Watch fraction between 0.0 and 1.0 (uses playedPercentage or the position / duration ratio).
    var playbackFraction: Double? {
        if let percent = userData?.playedPercentage, percent > 0 {
            return min(max(percent / 100.0, 0.0), 1.0)
        }
        if let total = runTimeTicks, total > 0, let ticks = userData?.playbackPositionTicks, ticks > 0 {
            return min(max(Double(ticks) / Double(total), 0.0), 1.0)
        }
        return nil
    }

    /// "45 min left" or "1 hr 12 min left"
    var remainingText: String? {
        guard let total = runTimeTicks, total > 0, resumeSeconds > 0 else { return nil }
        let totalSeconds = Double(total) / ticksPerSecond
        let remainingSeconds = max(0, totalSeconds - resumeSeconds)
        let minutes = Int((remainingSeconds / 60).rounded(.up))
        guard minutes > 0 else { return nil }
        return Self.durationText(minutes: minutes).map { tr("\($0) left") }
    }

    /// Formatted duration, as on Plex: "1 hr 26 min", "2 hr" or "45 min".
    var formattedDuration: String? {
        guard let ticks = runTimeTicks else { return nil }
        return Self.durationText(minutes: Int(Double(ticks) / ticksPerSecond / 60))
    }

    static func durationText(minutes: Int) -> String? {
        guard minutes > 0 else { return nil }
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        return m > 0 ? tr("\(h) hr \(m) min") : tr("\(h) hr")
    }

    /// Main title: series name for an episode, otherwise the item name.
    var displayTitle: String {
        if let series = seriesName, !series.isEmpty {
            return series
        }
        return name
    }

    /// Page of the series for an episode or a season, the item itself otherwise. In "Recently added", Jellyfin returns
    /// a lone new episode instead of its series: its card shows the series (poster, title), so it opens the series.
    var seriesPageId: String {
        if !isSeries, let seriesId, !seriesId.isEmpty { return seriesId }
        return id
    }

    /// Place of an episode in its season.
    var episodeNumber: Int32? { itemType == "Episode" ? indexNumber : nil }

    /// "Episode 3, Pilot" for VoiceOver, which would read "E3" letter by letter.
    var spokenName: String { episodeNumber.map { "\(tr("Episode \($0)")), \(name)" } ?? name }

    /// Subtitle for episodes: "S1:E3 · Episode title"
    var episodeSubtitle: String? {
        guard let series = seriesName, !series.isEmpty else { return nil }
        var parts: [String] = []
        if let season = parentIndexNumber, let ep = indexNumber {
            parts.append(String(format: "S%d:E%d", season, ep))
        } else if let ep = indexNumber {
            parts.append(tr("Episode \(ep)"))
        }
        if !name.isEmpty && name != series {
            parts.append(name)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Info line: "2014 · 169 min · PG-13 · ★ 8.7 · MKV"
    var infoLine: String {
        var parts: [String] = []
        if let year = productionYear { parts.append(String(year)) }
        if let dur = formattedDuration { parts.append(dur) }
        if let rating = officialRating { parts.append(rating) }
        if let score = communityRating { parts.append(String(format: "★ %.1f", score)) }
        if let container { parts.append(container.uppercased()) }
        return parts.joined(separator: " · ")
    }

    /// Name used for alphabetical sorting (uses SortName if available, otherwise Name).
    var effectiveSortName: String {
        if let sortName, !sortName.isEmpty {
            return sortName
        }
        return name
    }

    /// First letter for the alphabetical index ("A"..."Z" or "#").
    var sectionLetter: String {
        let clean = effectiveSortName
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = clean.first, first.isLetter else { return "#" }
        return String(first).uppercased()
    }

    /// Formatted release date: "15 Jun 2017" or the year
    var formattedReleaseDate: String {
        if let premiereDate, !premiereDate.isEmpty {
            let iso = ISO8601DateFormatter()
            if let date = iso.date(from: premiereDate) {
                let df = DateFormatter()
                // Same language as the rest of the interface ("Apr 25, 2001" in English, "25 avr. 2001" in French).
                df.locale = TrackGrouping.interfaceLocale
                df.dateStyle = .medium
                df.timeStyle = .none
                return df.string(from: date)
            }
            // Try with a YYYY-MM-DD prefix
            if premiereDate.count >= 10 {
                let sub = String(premiereDate.prefix(10))
                let dfInput = DateFormatter()
                dfInput.dateFormat = "yyyy-MM-dd"
                if let d = dfInput.date(from: sub) {
                    let dfOutput = DateFormatter()
                    dfOutput.locale = TrackGrouping.interfaceLocale
                    dfOutput.dateStyle = .medium
                    return dfOutput.string(from: d)
                }
            }
        }
        if let year = productionYear {
            return String(year)
        }
        return ""
    }

    /// Director(s) of the movie
    var directorsText: String? {
        let directors = people.filter { $0.roleType?.localizedCaseInsensitiveContains("Director") == true }
        if !directors.isEmpty {
            return directors.map(\.name).joined(separator: ", ")
        }
        return nil
    }

    /// Main actors
    var starringActors: [Person] {
        people.filter { $0.roleType == nil || $0.roleType?.localizedCaseInsensitiveContains("Actor") == true }
    }

    /// Names of the main actors for the header line (up to 3)
    var starringText: String? {
        let actors = starringActors.prefix(3)
        if !actors.isEmpty {
            return actors.map(\.name).joined(separator: ", ")
        }
        return nil
    }

    /// Actual resolution computed from the video dimensions (width / height)
    var resolutionBadge: String? {
        formatResolutionTier(width: width.map(Int.init), height: height.map(Int.init))
    }

    /// Duration in minutes (useful for displaying episodes).
    var durationMinutes: Int? {
        guard let ticks = runTimeTicks else { return nil }
        let totalMinutes = Int(Double(ticks) / ticksPerSecond / 60)
        return totalMinutes > 0 ? totalMinutes : nil
    }

    /// Tells whether the item is a TV series.
    var isSeries: Bool {
        itemType?.caseInsensitiveCompare("Series") == .orderedSame
    }

    /// Tooltip of the quick play button, depending on what playing will do.
    var playHelp: String {
        if isSeries { return tr("Continue the series") }
        if isContainer { return tr("Play the content") }
        return isAudio ? tr("Listen") : tr("Play the movie")
    }

    /// Text of an episode's play button: "Resume S1:E3" or "Play S1:E3".
    var playButtonTitle: String {
        let isStarted = resumeSeconds > 0
        guard let episode = indexNumber else { return isStarted ? tr("Resume") : tr("Play") }
        guard let season = parentIndexNumber else { return isStarted ? tr("Resume episode \(episode)") : tr("Play episode \(episode)") }
        let code = "S\(season):E\(episode)"
        return isStarted ? tr("Resume \(code)") : tr("Play \(code)")
    }

    var isSeason: Bool { typeIs(["Season"]) }

    var isMovie: Bool { typeIs(["Movie"]) }

    private func typeIs(_ names: [String]) -> Bool {
        guard let itemType else { return false }
        return names.contains { itemType.caseInsensitiveCompare($0) == .orderedSame }
    }

    /// An item that can be played directly (movie, episode, audiobook, audio file…), as opposed
    /// to a series, readable eBook, or container (folder, season, album, author).
    var isDirectlyPlayable: Bool {
        !isSeries && !isContainer && !isBook
    }

    /// Readable eBook / comic item (`Book`: `.epub`, `.pdf`, `.cbz`…), distinct from `AudioBook`.
    var isBook: Bool {
        typeIs(["Book"])
    }

    /// Audiobook or audio file that can be played directly.
    var isAudio: Bool {
        typeIs(["AudioBook", "Audio"])
    }

    /// Audiobook item (often a single `.m4b` with chapters, or a folder of tracks).
    var isAudioBook: Bool {
        typeIs(["AudioBook"])
    }

    /// Folder of files, whatever they are.
    var isFolder: Bool { typeIs(["Folder"]) }

    /// Music track (`Audio` item in a music library).
    var isMusicTrack: Bool {
        typeIs(["Audio"])
    }

    /// Music album, whose tracks stay in their order.
    var isMusicAlbum: Bool {
        typeIs(["MusicAlbum"])
    }

    /// "Alone - S3:E1 - A New Land": title of a picture taken in the player.
    var captureTitle: String { [displayTitle, episodeSubtitle].compactMap { $0 }.joined(separator: " - ") }

    /// List made by a user, of videos as well as songs (see `PlaylistDetailView`).
    var isPlaylist: Bool { typeIs(["Playlist"]) }

    /// Films that belong together (a saga).
    var isCollection: Bool { typeIs(["BoxSet"]) }

    /// Can it be added to a playlist or a collection? (a series, a season or an album adds what it contains)
    var canJoinList: Bool {
        typeIs(["Movie", "Series", "Season", "Episode", "Video", "MusicVideo", "Audio", "MusicAlbum", "MusicArtist", "AudioBook"])
    }

    /// Music artist portrait container.
    var isMusicArtist: Bool {
        typeIs(["MusicArtist"])
    }

    /// An item that groups other items (author, album, folder, collection): it is opened to see its content.
    var isContainer: Bool {
        typeIs(["Folder", "CollectionFolder", "MusicAlbum", "MusicArtist", "BoxSet", "PhotoAlbum", "Playlist", "Season"])
    }

    /// Cover aspect ratio: movie poster (2:3), square cover for audio.
    var cardAspectRatio: Double {
        if isSeries || typeIs(["Movie", "Episode", "Video"]) { return 2.0 / 3.0 }
        if isPlaylist { return 1 } // whatever the photo chosen
        if let ratio = primaryImageAspectRatio, ratio > 0 { return min(max(ratio, 0.5), 1.8) }
        return isAudio || typeIs(["MusicAlbum", "MusicArtist"]) ? 1.0 : 2.0 / 3.0
    }

    /// Single card shape for a grid or a row: the most frequent one among its items (2:3 if empty).
    /// Cards of one container then have the same height: tidier, and a lazy container whose
    /// cards differ in height never stops measuring them again (the home froze that way).
    static func commonCardAspectRatio(of items: some Sequence<Movie>) -> Double {
        // Ratios close to each other (0.66 and 0.67) count as one shape.
        var counts: [Double: Int] = [:]
        var exact: [Double: Double] = [:]
        var order: [Double] = []
        for item in items {
            let ratio = item.cardAspectRatio
            let key = (ratio * 100).rounded() / 100
            if counts[key] == nil { order.append(key); exact[key] = ratio }
            counts[key, default: 0] += 1
        }
        // On a tie, the shape seen first wins (stable result for the same list).
        guard let key = order.max(by: { (counts[$0] ?? 0) < (counts[$1] ?? 0) }) else { return 2.0 / 3.0 }
        return exact[key] ?? 2.0 / 3.0
    }
}

/// Returns the label of the resolution tier (e.g. "4K UHD", "1440p QHD", "1080p FHD", "720p HD", "480p")
func formatResolutionTier(width: Int?, height: Int?) -> String? {
    let w = width ?? 0
    let h = height ?? 0
    if w >= 3800 || h >= 2000 {
        return "4K UHD"
    } else if w >= 2400 || h >= 1350 {
        return "1440p QHD"
    } else if w >= 1900 || h >= 1000 {
        return "1080p FHD"
    } else if w >= 1200 || h >= 700 {
        return "720p HD"
    } else if h > 0 {
        return "\(h)p"
    }
    return nil
}

extension Movie {
    /// Summary ready to show: HTML and stray characters removed (nil when nothing is left).
    var cleanOverview: String? {
        guard let overview else { return nil }
        let text = OverviewText.clean(overview)
        return text.isEmpty ? nil : text
    }
}

/// Turns a summary from the server into plain text (pure function, tested). Audiobook tags and some metadata
/// providers send HTML (`<p>`, `<br>`, `&amp;`, `&#39;`), escaped line breaks or invisible characters.
enum OverviewText {
    static func clean(_ raw: String) -> String {
        var text = raw
        // Line breaks written as HTML, then every other tag.
        text = text.replacingOccurrences(of: #"(?i)<\s*br\s*/?\s*>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)</\s*(p|div|h[1-6])\s*>"#, with: "\n\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)<\s*li[^>]*>"#, with: "\n• ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        text = decodeEntities(text)
        // Line breaks written as "\n" text, Windows line ends.
        text = text.replacingOccurrences(of: "\\r\\n", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // Invisible characters, the "�" of a bad encoding and control characters.
        let invisible: Set<Unicode.Scalar> = ["\u{FFFD}", "\u{FEFF}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{00AD}"]
        text.unicodeScalars.removeAll { scalar in
            invisible.contains(scalar)
                || (CharacterSet.controlCharacters.contains(scalar) && scalar != "\n" && scalar != "\t")
        }
        // Spaces: single spaces inside a line, no space at the ends, at most one empty line in a row.
        text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        text = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "laquo": "«", "raquo": "»", "hellip": "…", "mdash": "—", "ndash": "–",
        "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“", "eacute": "é", "egrave": "è", "agrave": "à",
    ]

    /// `&amp;`, `&#39;`, `&#x27;`… → the character. Unknown entities stay as they are.
    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&"),
              let regex = try? NSRegularExpression(pattern: "&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);") else { return text }
        var result = ""
        var last = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text), let body = Range(match.range(at: 1), in: text) else { continue }
            result += text[last..<whole.lowerBound]
            let name = String(text[body])
            var decoded: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                decoded = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if name.hasPrefix("#") {
                decoded = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                decoded = namedEntities[name.lowercased()]
            }
            result += decoded ?? String(text[whole])
            last = whole.upperBound
        }
        result += text[last...]
        return result
    }
}

extension UserView {
    /// See `EnvironmentValues.folderSymbol`.
    var folderSymbol: String {
        switch collectionType?.lowercased() {
        case "books": "book.closed"
        case "music": "music.note"
        default: "film"
        }
    }
}
