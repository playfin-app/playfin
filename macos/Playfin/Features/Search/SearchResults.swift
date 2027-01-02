import SwiftUI

/// A group of results: a library, or a type (Movies, Series, Audiobooks…).
struct SearchSection: Identifiable {
    /// Two libraries may have the same name.
    let id: String
    let title: String
    let folderSymbol: String
    var items: [Movie]

    init(title: String, items: [Movie], library: UserView? = nil) {
        id = library?.id ?? title
        self.title = title
        self.items = items
        folderSymbol = library?.folderSymbol ?? "film"
    }

    /// Shown apart: their picture is that of a scene, not a poster.
    var episodes: [Movie] { items.filter { $0.itemType == "Episode" } }
    var posters: [Movie] { items.filter { $0.itemType != "Episode" } }

    /// "60+": the server was asked for no more.
    static func count(_ number: Int) -> String { number < AppModel.searchLimit ? String(number) : "\(AppModel.searchLimit)+" }
}

/// Sorts titles by type, in a fixed order (pure function, tested).
enum SearchGrouping {
    static func sections(from items: [Movie]) -> [SearchSection] {
        let groups: [(title: String, types: [String])] = [
            (tr("Movies"), ["Movie"]), (tr("Series"), ["Series"]), (tr("Episodes"), ["Episode"]),
            (tr("Audiobooks"), ["AudioBook"]), (tr("Books"), ["Book"]),
            (tr("Music"), ["Audio", "MusicAlbum", "MusicArtist"]), (tr("Collections"), ["BoxSet"]),
            (tr("Playlists"), ["Playlist"])
        ]
        var used = Set<String>()
        var result: [SearchSection] = []
        for group in groups {
            let matching = items.filter { item in
                group.types.contains { item.itemType?.caseInsensitiveCompare($0) == .orderedSame }
            }
            matching.forEach { used.insert($0.id) }
            if !matching.isEmpty { result.append(SearchSection(title: group.title, items: matching)) }
        }
        let others = items.filter { !used.contains($0.id) }
        if !others.isEmpty { result.append(SearchSection(title: tr("Other"), items: others)) }
        return result
    }
}

/// What a search shows: everything the library has, one library, or what it does not have.
enum SearchScope: Hashable {
    case all
    case section(String)
    case toAdd
}

/// What was found for a text, in the library and outside it. Each half comes at its own pace.
@MainActor
@Observable
final class SearchResults {
    private(set) var sections: [SearchSection] = []
    private(set) var isSearching = false
    /// Server unreachable: only what is saved on this Mac.
    private(set) var isLocalFallback = false
    private(set) var problem: String?
    /// The library has nothing. Stays so while the next letters are searched for: the page does not blink.
    private(set) var hasNothing = false

    private(set) var isSearchingOutside = false
    private(set) var outsideProblem: String?
    private var outside: [RequestableTitle] = []
    /// What the request server says that the library has, when this is what it finds first (identifiers of the library).
    private var known: (text: String, ids: [String]) = ("", [])
    /// The text of `sections`.
    private var searched = ""

    /// There is something to come back to from "To add": titles, or why there are none.
    var hasLibraryPage: Bool { !sections.isEmpty || problem != nil || isLocalFallback }

    /// What the user has clicked.
    var chosen = SearchScope.all

    /// The choice of the user, unless there is nothing there any more. Nothing in the library: what can be added.
    func scope(canAdd: Bool) -> SearchScope {
        switch chosen {
        case .toAdd where canAdd: return .toAdd
        case .section(let id) where sections.contains(where: { $0.id == id }): return chosen
        default: return canAdd && hasNothing ? .toAdd : .all
        }
    }

    /// Titles that the library does not have, or not entirely, as they stand now.
    func toAdd(_ requests: RequestsModel) -> [RequestableTitle] {
        // The request server looks at the library from time to time only: a film just added may be unknown to it.
        let owned = Set(sections.flatMap(\.items).filter(\.isMovie).map { Self.name($0.name, $0.productionYear) })
        return outside.map(requests.current).filter { title in
            title.status != .available && !(title.kind == .movie && owned.contains(Self.name(title.title, title.year)))
        }
    }

    private static func name(_ title: String, _ year: Int32?) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) + " \(year ?? 0)"
    }

    /// `delay`: not one request per typed letter.
    func searchLibrary(_ text: String, in model: AppModel, delay: Duration = .milliseconds(250)) async {
        guard !text.isEmpty else {
            (sections, searched, problem) = ([], "", nil)
            (isSearching, isLocalFallback, hasNothing, chosen) = (false, false, false, .all)
            return
        }
        isSearching = true
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled else { return }
        let outcome = await model.search(text)
        guard !Task.isCancelled else { return }
        isSearching = false
        (problem, isLocalFallback, hasNothing) = (nil, false, false)
        switch outcome {
        case .results(let found):
            (sections, searched) = (found, text)
            hasNothing = found.isEmpty
            await findOtherNames(in: model)
        case .localOnly(let found): (sections, isLocalFallback) = (found, true)
        case .failed(let message): (sections, problem) = ([], message)
        }
    }

    /// The delay is longer than for the library: this server asks another one.
    func searchOutside(_ text: String, in model: AppModel, delay: Duration = .milliseconds(500)) async {
        guard !text.isEmpty, model.requests.address != nil else {
            (outside, known, outsideProblem, isSearchingOutside) = ([], ("", []), nil, false)
            return
        }
        isSearchingOutside = true
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled else { return }
        do {
            let found = try await model.requests.search(text)
            guard !Task.isCancelled else { return }
            (outside, outsideProblem) = (found, nil)
            known = (text, found.first?.libraryPage == nil ? [] : found.compactMap(\.libraryPage))
        } catch {
            guard !Task.isCancelled else { return }
            (outside, known, outsideProblem) = ([], ("", []), RequestText.message(for: error))
        }
        isSearchingOutside = false
        await findOtherNames(in: model)
    }

    /// The library is searched for the names it shows, the request server for all of them: a film in English is also found by its
    /// French title.
    private func findOtherNames(in model: AppModel) async {
        let text = searched
        guard hasNothing, known.text == text, let client = model.client else { return }
        let ids = known.ids.prefix(8)
        let found = await withTaskGroup(of: Movie?.self) { group in
            // Nil: no longer in the library.
            for id in ids { group.addTask { try? await client.itemDetails(itemId: id) } }
            return await group.reduce(into: [String: Movie]()) { all, item in if let item { all[item.id] = item } }
        }
        guard !Task.isCancelled, hasNothing, searched == text, !found.isEmpty else { return }
        let items = ids.compactMap { found[$0] }
        model.remember(items)
        sections = [SearchSection(title: tr("Under another name"), items: items)]
        hasNothing = false
    }

    /// Deleted from the server.
    func forget(_ ids: Set<String>) {
        guard !sections.isEmpty else { return }
        for index in sections.indices { sections[index].items.removeAll { ids.contains($0.id) } }
        sections.removeAll(where: \.items.isEmpty)
        hasNothing = sections.isEmpty
    }
}
