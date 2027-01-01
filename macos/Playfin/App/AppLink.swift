import Foundation

/// Links that act on the app ("playfin://resume"), for the Shortcuts app and therefore for Siri. The actions that an app
/// can offer there itself (App Intents) need an Apple developer account: macOS does not recognise this one without it.
/// A web page can open them too: nothing here deletes or changes anything.
enum AppLink: Equatable {
    case resume
    case playPause
    case play(title: String)
    case pauseLater(minutes: Int)

    /// "playfin", or the one of the test copy of the app: a link never opens the wrong one.
    static let scheme: String = {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        return (types?.first?["CFBundleURLSchemes"] as? [String])?.first ?? "playfin"
    }()

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ name: String) -> String? {
            parts.queryItems?.first { $0.name == name }?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        switch url.host()?.lowercased() {
        case "resume": self = .resume
        case "playpause": self = .playPause
        case "play":
            guard let title = value("title"), !title.isEmpty else { return nil }
            self = .play(title: String(title.prefix(200)))
        case "pause":
            guard let minutes = value("minutes").flatMap(Int.init), (1...600).contains(minutes) else { return nil }
            self = .pauseLater(minutes: minutes)
        default: return nil
        }
    }
}

extension AppModel {
    func open(_ url: URL) {
        guard let link = AppLink(url) else {
            offlineAlertMessage = tr("Playfin does not know this link.")
            return
        }
        switch link {
        case .playPause:
            activeController?.togglePlayPause()
        case .pauseLater(let minutes):
            if activeController != nil { sleepTimer.start(.minutes(minutes)) }
        case .resume:
            forgetPlayRequest()
            let request = playRequest
            Task { if await sessionIsOpen(), request == playRequest { resumeLast() } }
        case .play(let title):
            forgetPlayRequest()
            let request = playRequest
            Task { if await sessionIsOpen(), request == playRequest, let client { await play(titled: title, client, request: request) } }
        }
    }

    /// Waits until the library is there: the app may have been opened by the link.
    func sessionIsOpen(attempts: Int = 200, pause: Duration = .milliseconds(150)) async -> Bool {
        for _ in 0..<attempts {
            if screen == .login { return false }
            if screen == .library, isSessionReady, client != nil { return true }
            try? await Task.sleep(for: pause)
        }
        return false
    }

    /// Last title started, otherwise the next episode to watch.
    private func resumeLast() {
        if let item = resume.first ?? nextUp.first { play(item) } else { offlineAlertMessage = tr("Nothing to resume.") }
    }

    /// `request`: something else played meanwhile wins.
    private func play(titled title: String, _ client: JellyfinClient, request: Int) async {
        do {
            let found = try await client.search(term: title, limit: 30).filter(\.canStartFromLink)
            guard self.client === client, request == playRequest else { return }
            // The exact name before those that only contain it.
            let exact = found.first { $0.name.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            if let item = exact ?? found.first { play(item) } else { offlineAlertMessage = tr("\"\(title)\" is not in the library.") }
        } catch {
            if isSessionExpired(error) { fail(error, for: client) }
            guard self.client === client, request == playRequest else { return }
            offlineAlertMessage = message(for: error)
        }
    }
}

extension Movie {
    /// Neither a person nor a book to read.
    var canStartFromLink: Bool { isMovie || isSeries || isSeason || isAudio || isMusicAlbum || isPlaylist || itemType == "Episode" }
}
