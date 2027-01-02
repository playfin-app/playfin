import CoreSpotlight
import Foundation
import os

/// A title given to Spotlight.
struct SpotlightTitle: Equatable, Sendable {
    let id: String
    let name: String
    let detail: String
    let isMusic: Bool

    init(_ item: Movie) {
        id = item.id
        name = item.name
        let year = item.productionYear.map(String.init)
        detail = [year, item.genres.prefix(2).joined(separator: ", "), item.cleanOverview]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        isMusic = item.isMusicAlbum || item.isMusicArtist
    }
}

/// Index of the Mac. Another one takes its place in the tests.
protocol SearchIndex: Sendable {
    func add(_ titles: [SpotlightTitle], to profile: String) async throws
    func remove(_ ids: Set<String>, from profile: String) async throws
    func remove(profile: String) async throws
    func removeAll() async throws
}

struct SystemSearchIndex: SearchIndex {
    func add(_ titles: [SpotlightTitle], to profile: String) async throws {
        let items = titles.map { title in
            let attributes = CSSearchableItemAttributeSet(contentType: title.isMusic ? .audio : .movie)
            attributes.title = title.name
            attributes.contentDescription = title.detail
            let item = CSSearchableItem(
                uniqueIdentifier: SpotlightItem(profile: profile, itemId: title.id).identifier, domainIdentifier: profile, attributeSet: attributes
            )
            // A month by default: the library of a server that is away for long would vanish.
            item.expirationDate = .distantFuture
            return item
        }
        try await CSSearchableIndex.default().indexSearchableItems(items)
    }

    func remove(_ ids: Set<String>, from profile: String) async throws {
        try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: ids.map { SpotlightItem(profile: profile, itemId: $0).identifier })
    }

    func remove(profile: String) async throws {
        try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [profile])
    }

    func removeAll() async throws {
        try await CSSearchableIndex.default().deleteAllSearchableItems()
    }
}

/// What a click in Spotlight brings back: the title and the profile it belongs to.
struct SpotlightItem: Equatable {
    let profile: String
    let itemId: String

    var identifier: String { "\(profile)|\(itemId)" }

    init(profile: String, itemId: String) {
        self.profile = profile
        self.itemId = itemId
    }

    init?(identifier: String) {
        let parts = identifier.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        self.init(profile: String(parts[0]), itemId: String(parts[1]))
    }
}

extension AppModel {
    private static let spotlightKey = "Playfin_Spotlight"
    /// The library is given again after this long.
    static let spotlightFreshness: TimeInterval = 24 * 3600

    private var spotlightDates: [String: Double] {
        get { Self.userDefaults.dictionary(forKey: Self.spotlightKey) as? [String: Double] ?? [:] }
        set { Self.userDefaults.set(newValue, forKey: Self.spotlightKey) }
    }

    /// One thing at a time: a removal asked for before must not come after.
    @discardableResult
    private func inTurn(_ work: @escaping @MainActor (AppModel) async -> Void) -> Task<Void, Never> {
        let former = spotlightTask
        let task = Task { [weak self] in
            await former?.value
            if let self { await work(self) }
        }
        spotlightTask = task
        return task
    }

    /// Gives the titles of the library to Spotlight, once a day. They stay on this Mac.
    func updateSpotlight(force: Bool = false) async {
        await inTurn { await $0.giveLibraryToSpotlight(force: force) }.value
    }

    private func giveLibraryToSpotlight(force: Bool) async {
        guard settings.values.spotlight, let searchIndex, let client, let profile = activeProfileKey, !isServerUnreachable else { return }
        let age = Date().timeIntervalSince1970 - (spotlightDates[profile] ?? 0)
        guard force || !(0..<Self.spotlightFreshness).contains(age) else { return }
        var titles: [SpotlightTitle] = []
        for library in libraries {
            // Books: the first level only (authors and books), not every chapter.
            guard let found = await spotlightTitles(of: library, client: client) else { return }
            titles += found
        }
        guard self.client === client, settings.values.spotlight, !titles.isEmpty else { return }
        // Until everything is there: stopped in the middle, it starts again at the next launch.
        spotlightDates[profile] = nil
        do {
            // Those the server no longer has go away with the former ones.
            try await searchIndex.remove(profile: profile)
            for start in stride(from: 0, to: titles.count, by: 500) {
                // Switched off, or another profile: what comes next in turn cleans up if it must.
                guard self.client === client, settings.values.spotlight else { return }
                try await searchIndex.add(Array(titles[start..<min(start + 500, titles.count)]), to: profile)
            }
            if self.client === client { spotlightDates[profile] = Date().timeIntervalSince1970 }
        } catch {
            logger.error("Spotlight refused the library: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Nil if the server did not answer, or if the profile was changed.
    private func spotlightTitles(of library: UserView, client: JellyfinClient) async -> [SpotlightTitle]? {
        let types: String? = switch library.collectionType {
        case "movies": "Movie"
        case "tvshows": "Series"
        case "music": "MusicArtist,MusicAlbum"
        case "books": nil
        case "boxsets": "BoxSet"
        case "playlists": "Playlist"
        default: "Movie,Series"
        }
        var titles: [SpotlightTitle] = []
        var received = 0
        while true {
            let page: LibraryPage
            do {
                page = try await client.libraryItems(
                    parentId: library.id, startIndex: UInt32(received), limit: 500, sortBy: "SortName", sortOrder: "Ascending", includeItemTypes: types
                )
            } catch {
                if isSessionExpired(error) { fail(error, for: client) }
                return nil
            }
            guard self.client === client else { return nil }
            titles += page.items.map(SpotlightTitle.init)
            received += page.items.count
            if page.items.isEmpty || received >= Int(page.totalRecordCount) { return titles }
        }
    }

    /// The setting was changed.
    func spotlightChanged(isOn: Bool) {
        guard !isOn else { Task { await updateSpotlight(force: true) }; return }
        inTurn { model in
            model.spotlightDates = [:]
            try? await model.searchIndex?.removeAll()
        }
    }

    func removeFromSpotlight(profile: String) {
        inTurn { model in
            model.spotlightDates[profile] = nil
            try? await model.searchIndex?.remove(profile: profile)
        }
    }

    /// Deleted from the server: without waiting for the next time the library is given.
    func removeFromSpotlight(_ ids: Set<String>) {
        guard let profile = activeProfileKey else { return }
        inTurn { try? await $0.searchIndex?.remove(ids, from: profile) }
    }

    /// A title was chosen in Spotlight. Its page opens once the session of its profile is open.
    func openFromSpotlight(_ identifier: String) {
        guard screen != .login, let item = SpotlightItem(identifier: identifier) else { return }
        pendingSpotlightItem = item
        openPendingItem()
    }

    func openPendingItem() {
        guard let item = pendingSpotlightItem, screen == .library, isSessionReady else { return }
        guard item.profile == activeProfileKey else {
            if let profile = profiles.first(where: { $0.id == item.profile }) {
                switchProfile(profile)
            } else {
                pendingSpotlightItem = nil
                removeFromSpotlight(profile: item.profile)
            }
            return
        }
        pendingSpotlightItem = nil
        guard let client else { return }
        Task {
            if movie(id: item.itemId) == nil {
                do {
                    let found = try await client.itemDetails(itemId: item.itemId)
                    guard self.client === client else { return }
                    remember([found], from: client)
                } catch {
                    guard self.client === client else { return }
                    if isSessionExpired(error) { fail(error, for: client) } else { offlineAlertMessage = tr("This title could not be opened.") }
                    return
                }
            }
            isMusicPlayerExpanded = false // it would hide the page
            openPage(.movie(item.itemId))
        }
    }
}
