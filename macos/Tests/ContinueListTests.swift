import XCTest
@testable import Playfin

/// "Continue watching": titles in progress, and the next episodes of the series being watched.
@MainActor
final class ContinueListTests: AppTestCase {
    private func item(_ id: String, series: String? = nil, played date: String?) -> Movie {
        var item = makeItem(id: id, type: series == nil ? "Movie" : "Episode")
        item.seriesId = series
        item.userData = UserData(playbackPositionTicks: 0, played: false, playedPercentage: nil, isFavorite: false, lastPlayedDate: date)
        return item
    }

    private func ids(_ resume: [Movie], _ nextUp: [Movie]) -> [String] { ContinueList.items(resume: resume, nextUp: nextUp).map(\.id) }

    func testTheNextEpisodeComesAtItsPlace() {
        let resume = [item("film", played: "2027-01-03T20:00:00Z"), item("old", played: "2027-01-01T20:00:00Z")]
        XCTAssertEqual(ids(resume, [item("a2", series: "a", played: "2027-01-02T20:00:00Z"), item("b2", series: "b", played: "2027-01-04T20:00:00.5Z")]),
                       ["b2", "film", "a2", "old"], "the last watched first")
        XCTAssertEqual(ids(resume, [item("x2", series: "x", played: nil), item("a2", series: "a", played: "2027-01-02T20:00:00Z")]), ["film", "a2", "old", "x2"])
        XCTAssertEqual(ids([], [item("a2", series: "a", played: nil)]), ["a2"])
        // A book that only this Mac knows has no date: it keeps its place.
        XCTAssertEqual(ids([item("book", played: nil)], [item("a2", series: "a", played: "2027-01-02T20:00:00Z")]), ["book", "a2"])
    }

    func testOneCardForASeries() {
        let started = item("a1", series: "a", played: "2027-01-01T20:00:00Z")
        // The server also gives the episode in progress as the next one.
        XCTAssertEqual(ids([started], [item("a1", series: "a", played: "2027-01-01T20:00:00Z")]), ["a1"])
        XCTAssertEqual(ids([started], [item("a2", series: "a", played: "2027-01-01T20:00:00Z")]), ["a1"])
        XCTAssertEqual(ids([], [item("a2", series: "a", played: nil), item("a3", series: "a", played: nil)]), ["a2"])
    }
}
