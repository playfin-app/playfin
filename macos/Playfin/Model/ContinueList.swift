import Foundation

/// "Continue watching": what is in progress, and the next episode of the series being watched (pure function, tested).
enum ContinueList {
    /// The last watched first. Both lists already are in this order.
    static func items(resume: [Movie], nextUp: [Movie]) -> [Movie] {
        let inProgress = Set(resume.map(\.id))
        // One card for a series: its episode in progress, otherwise the next one.
        var series = Set(resume.compactMap(\.seriesId))
        let waiting = nextUp.filter { episode in
            guard !inProgress.contains(episode.id) else { return false }
            return episode.seriesId.map { series.insert($0).inserted } ?? true
        }
        // Without a date, its place is not known: after the rest.
        var dated = waiting.filter { $0.lastPlayed != nil }.sorted { ($0.lastPlayed ?? "") > ($1.lastPlayed ?? "") }[...]
        var result: [Movie] = []
        for item in resume {
            while let next = dated.first, let date = item.lastPlayed, (next.lastPlayed ?? "") > date { result.append(dated.removeFirst()) }
            result.append(item)
        }
        return result + dated + waiting.filter { $0.lastPlayed == nil }
    }
}

private extension Movie {
    /// Dates of the server, all written the same way: their order is that of their letters.
    var lastPlayed: String? { userData?.lastPlayedDate }
}

extension AppModel {
    var toContinue: [Movie] { ContinueList.items(resume: resume, nextUp: nextUp) }

    /// What was watched has changed: the server now gives other episodes in progress, and other next ones.
    func reloadHome(_ client: JellyfinClient) async {
        if let home = try? await client.home(), self.client === client { setHome(home) }
    }
}
