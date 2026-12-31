import Observation
import SwiftUI

/// File that subtitles are looked for: the one being played, or the one of a page.
struct SubtitleTarget: Equatable {
    let itemId: String
    var versionId: String?
    /// Set in the player: once another video plays, the subtitles that arrive are not for it.
    var playedFile: String?

    init(itemId: String, versionId: String? = nil) {
        self.itemId = itemId
        self.versionId = versionId
    }

    init(_ playback: Playback) {
        itemId = playback.movie.id
        versionId = playback.versionId
        playedFile = playback.fileKey
    }
}

/// Search for subtitles on the web, made by the server for a video.
@MainActor
@Observable
final class SubtitleSearch {
    enum State: Equatable {
        case idle, searching
        case found([OnlineSubtitle])
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Language of these results.
    private(set) var language: String?
    /// Subtitles that the server is downloading.
    private(set) var addingId: String?
    /// The server could not add the last ones chosen.
    private(set) var addingFailed = false
    /// Changes with each search: a late answer is that of another language.
    @ObservationIgnored private var round = 0
    /// How long the server is given to list the new file, and how often it is asked. Shorter in the tests.
    @ObservationIgnored var attempts = 20
    @ObservationIgnored var pause: Duration = .seconds(1)

    init(state: State = .idle, language: String? = nil) {
        self.state = state
        self.language = language
    }

    /// Opened again: the results are still there.
    func hasResults(in language: String) -> Bool {
        guard case .found = state else { return false }
        return language == self.language
    }

    func search(language: String, for target: SubtitleTarget, _ model: AppModel) async {
        guard let client = model.client else { return }
        round += 1
        let round = round
        state = .searching
        self.language = language
        addingFailed = false
        do {
            let found = try await client.searchOnlineSubtitles(itemId: target.versionId ?? target.itemId, language: language)
            guard round == self.round, model.client === client else { return }
            state = .found(found)
        } catch {
            if model.isSessionExpired(error) { model.fail(error, for: client) }
            guard round == self.round, model.client === client || model.client == nil else { return }
            // The window was closed meanwhile: searched again at its next opening.
            state = Task.isCancelled ? .idle : .failed(Self.message(for: error))
        }
    }

    static func message(for error: Error) -> String {
        switch error as? JellyfinError {
        case .Forbidden: tr("The server does not allow this account to look for subtitles.")
        case .Network, .ServerUnreachable: tr("The server could not be reached, or the search took too long.")
        default: tr("The search failed on the server.")
        }
    }

    /// Has the server download them, then waits until it lists them with the video. Nil if they do not come, or if the
    /// video is no longer the one being played.
    func add(_ subtitle: OnlineSubtitle, to target: SubtitleTarget, _ model: AppModel) async -> ExternalSubtitle? {
        guard addingId == nil, let client = model.client else { return nil }
        addingId = subtitle.id
        addingFailed = false
        defer { addingId = nil }
        let isCurrent = { model.client === client && (target.playedFile == nil || model.playback?.fileKey == target.playedFile) }
        let list = { try await client.externalSubtitles(itemId: target.itemId, sourceId: target.versionId) }
        do {
            let before = try await list()
            guard isCurrent() else { return nil }
            try await client.downloadOnlineSubtitle(itemId: target.versionId ?? target.itemId, subtitleId: subtitle.id)
            for _ in 0..<attempts {
                try await Task.sleep(for: pause)
                guard isCurrent() else { return nil }
                let after = try await list()
                // Also after the answer: the next episode may have started meanwhile.
                guard isCurrent() else { return nil }
                if let added = Self.added(in: after, since: before) {
                    model.mediaVersionsCache[target.itemId] = nil // described again with them
                    return added
                }
            }
        } catch is CancellationError {
            return nil
        } catch {
            if model.isSessionExpired(error) { model.fail(error, for: client) }
        }
        addingFailed = isCurrent()
        return nil
    }

    /// The new one. Not found by its address: the server numbers the others again. An old server does not tell the file:
    /// the name and the language then have to do.
    static func added(in after: [ExternalSubtitle], since before: [ExternalSubtitle]) -> ExternalSubtitle? {
        func key(_ subtitle: ExternalSubtitle) -> String { subtitle.path ?? "\(subtitle.language ?? "")|\(subtitle.title)" }
        var known: [String: Int] = [:]
        for subtitle in before { known[key(subtitle), default: 0] += 1 }
        return after.last { subtitle in after.filter { key($0) == key(subtitle) }.count > known[key(subtitle)] ?? 0 }
    }
}

/// Texts of a result (pure functions, tested).
enum OnlineSubtitleText {
    static func badges(_ subtitle: OnlineSubtitle) -> [String] {
        [
            subtitle.isExactMatch ? tr("Made for this file") : nil,
            subtitle.isMachineTranslated ? tr("Machine translation") : nil,
            subtitle.isForced ? tr("Forced") : nil,
            subtitle.isHearingImpaired ? "SDH" : nil
        ].compactMap { $0 }
    }

    static func details(_ subtitle: OnlineSubtitle) -> String {
        [
            subtitle.provider, subtitle.format?.uppercased(),
            subtitle.downloads.map { $0 == 1 ? tr("1 download") : tr("\($0.formatted()) downloads") }, subtitle.rating.map { "★ " + String(format: "%.1f", $0) }
        ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Under the subtitles of a video, in the player as on its page.
struct FindSubtitlesButton: View {
    let access: AppModel.SubtitleSearchAccess
    let action: () -> Void

    var body: some View {
        if access != .unavailable {
            VStack(alignment: .leading, spacing: 4) {
                Divider().overlay(Theme.Colors.hairline).padding(.bottom, 10)
                Button(action: action) {
                    Label("Find subtitles online…", systemImage: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(access == .refused)
                .opacity(access == .refused ? 0.5 : 1)
                // Said, not hidden: otherwise nobody knows what is missing.
                if access == .refused {
                    Text("Your account may not add subtitles. In Jellyfin, an administrator can allow it: Dashboard ▸ Users.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
            .frame(width: 300)
        }
    }
}

/// Panel in the centre of the player, or window over the page of a video.
struct SubtitleSearchSheet: View {
    let target: SubtitleTarget
    let preferredLanguages: [String]
    @State var language: String
    let search: SubtitleSearch
    let onClose: () -> Void
    let onAdded: (ExternalSubtitle) -> Void
    @Environment(AppModel.self) private var model
    /// What the server lacks, once nothing was found.
    @State private var help: PluginHelp?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Find subtitles").font(.headline).foregroundStyle(.white)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).font(.title3)
                }
                .buttonStyle(.plain)
                .help("Close (Esc)")
            }
            Divider()
            Picker("Language", selection: $language) {
                ForEach(LanguageChoices.named(including: preferredLanguages), id: \.code) { Text($0.name).tag($0.code) }
            }
            .disabled(search.addingId != nil)
            results.frame(height: 260)
            Text(search.addingFailed
                ? "The server could not add these subtitles. Its plugin may have reached its daily limit."
                : "Your server searches with its own plugins, and keeps the file next to the video.")
                .font(.caption)
                .foregroundStyle(search.addingFailed ? AnyShapeStyle(Theme.Colors.warning) : AnyShapeStyle(.secondary))
        }
        .padding(22)
        .frame(width: 520)
        .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial).shadow(radius: 30))
        .environment(\.colorScheme, .dark)
        .onExitCommand(perform: onClose)
        .task(id: language) {
            if !search.hasResults(in: language) { await search.search(language: language, for: target, model) }
            guard search.state == .found([]) else { return }
            let answer = await model.pluginHelp(for: .subtitles)
            if !Task.isCancelled { help = answer }
        }
    }

    @ViewBuilder
    private var results: some View {
        switch search.state {
        case .idle, .searching:
            VStack(spacing: 10) {
                ProgressView()
                Text("Searching…").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            notice(message, systemImage: "exclamationmark.triangle")
        case .found(let list) where list.isEmpty:
            notice(help?.text(for: .subtitles) ?? tr("Nothing found in this language."), systemImage: "captions.bubble")
        case .found(let list):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(list, id: \.id) { row($0) }
                }
            }
        }
    }

    private func notice(_ text: String, systemImage: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage).font(.title2).foregroundStyle(.secondary)
            Text(text).font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ subtitle: OnlineSubtitle) -> some View {
        Button { add(subtitle) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(subtitle.name.isEmpty ? tr("Subtitles") : subtitle.name).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        ForEach(OnlineSubtitleText.badges(subtitle), id: \.self) { badge in
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.16)))
                        }
                        Text(OnlineSubtitleText.details(subtitle)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if search.addingId == subtitle.id {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(search.addingId != nil)
    }

    private func add(_ subtitle: OnlineSubtitle) {
        Task {
            guard let added = await search.add(subtitle, to: target, model) else { return }
            onAdded(added)
            onClose()
        }
    }
}
