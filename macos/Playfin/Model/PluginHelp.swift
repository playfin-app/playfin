import Foundation

/// A feature that only exists if the server has a plugin for it.
enum PluginFeature {
    case subtitles, lyrics

    /// The one to install, by its name in the catalogue of Jellyfin.
    var suggestion: String { self == .subtitles ? "Open Subtitles" : "LrcLib Lyrics" }

    /// Is this plugin made for it? Others than ours do the same.
    func isGiven(by name: String) -> Bool {
        let name = name.lowercased()
        switch self {
        // "Subtitle Extract" only reads those that are already in the files.
        case .subtitles:
            let others = ["subbuzz", "subscene", "podnapisi", "napisy", "addic7ed"]
            return (name.contains("subtitle") && !name.contains("extract")) || others.contains { name.contains($0) }
        case .lyrics: return name.contains("lyric") || name.contains("lrc")
        }
    }
}

/// Why nothing was found, in words that say what to do (pure functions, tested).
enum PluginHelp: Equatable {
    case missing
    case needsRestart(String)
    case turnedOff(String)
    case ready(String)
    /// Only an administrator may know the plugins of the server.
    case unknown

    init(_ feature: PluginFeature, among plugins: [ServerPlugin]) {
        let found = plugins.filter { feature.isGiven(by: $0.name) }
        if let active = found.first(where: { $0.state == .active }) {
            self = .ready(active.name)
        } else if let waiting = found.first(where: { $0.state == .needsRestart }) {
            self = .needsRestart(waiting.name)
        } else if let off = found.first {
            self = .turnedOff(off.name)
        } else {
            self = .missing
        }
    }

    func text(for feature: PluginFeature) -> String {
        let nothing = feature == .subtitles ? tr("Nothing found in this language.") : tr("No lyrics for this song.")
        let what = switch (self, feature) {
        case (.missing, .subtitles):
            tr("""
                Your server has no plugin to look for them. In Jellyfin, open Dashboard ▸ Plugins, install "Open Subtitles", restart the \
                server, then give the plugin an account of opensubtitles.com.
                """)
        case (.missing, .lyrics):
            tr("""
                Your server has no plugin to look for them. In Jellyfin, open Dashboard ▸ Plugins, install "LrcLib Lyrics", restart the \
                server, then run the scheduled task that downloads the missing lyrics.
                """)
        case (.needsRestart(let name), _): tr("The plugin \"\(name)\" is installed: restart your Jellyfin server to use it.")
        case (.turnedOff(let name), _): tr("The plugin \"\(name)\" is turned off, or does not work, on your server.")
        case (.ready(let name), .subtitles): tr("If it never finds anything, check the account given to the plugin \"\(name)\" in Jellyfin.")
        case (.ready, .lyrics): tr("For a new song, run the scheduled task of Jellyfin that downloads the missing lyrics.")
        case (.unknown, _):
            tr("Your server needs a plugin to look for them, such as \"\(feature.suggestion)\": ask the person who manages it.")
        }
        return "\(nothing)\n\n\(what)"
    }
}

extension AppModel {
    /// Asked each time that nothing was found: the plugin may have been installed meanwhile. Nil: the server did not say
    /// anything (no network, another profile), and there is nothing to advise.
    func pluginHelp(for feature: PluginFeature) async -> PluginHelp? {
        guard let client, !isServerUnreachable else { return nil }
        do {
            let plugins = try await client.plugins()
            return self.client === client ? PluginHelp(feature, among: plugins) : nil
        } catch JellyfinError.Forbidden {
            return self.client === client ? .unknown : nil
        } catch {
            if isSessionExpired(error) { fail(error, for: client) }
            return nil
        }
    }

    /// May subtitles be looked for on the web for this video?
    enum SubtitleSearchAccess { case allowed, refused, unavailable }

    func subtitleSearchAccess(for item: Movie?) -> SubtitleSearchAccess {
        guard !isServerUnreachable, ["Movie", "Episode"].contains(item?.itemType ?? ""), let rights = listRights else { return .unavailable }
        return rights.subtitles ? .allowed : .refused
    }
}
