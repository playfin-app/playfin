import XCTest
@testable import Playfin

/// Places in audiobooks that Jellyfin does not keep.
@MainActor
final class BookPlaceTests: AppTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("jn-places-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    /// As the server describes it. `minutes`: its length.
    private func book(_ minutes: Double = 600, at place: Double = 0, watched: Bool = false) -> Movie {
        var book = makeItem(id: "book", type: "AudioBook")
        book.runTimeTicks = ticks(minutes * 60)
        book.userData = UserData(playbackPositionTicks: ticks(place * 60), played: watched, playedPercentage: nil)
        return book
    }

    private func places(_ minutes: Double, in book: Movie, wasWatched: Bool = false) -> BookPlaces {
        let places = BookPlaces()
        places.open(profile: "a", in: folder)
        places.reached(ticks(minutes * 60), in: book, wasWatched: wasWatched)
        return places
    }

    func testOnlyWhatTheServerForgetsIsKept() {
        for (minutes, isKept) in [(0.05, false), (3.0, true), (4.9, true), (5.1, false), (300, false), (594.9, false)] {
            XCTAssertEqual(places(minutes, in: book()).all["book"] != nil, isKept, "\(minutes)")
        }
        // Ten hours: finished when less than five minutes are left, for the app too. A part of 20 minutes: below 10%.
        XCTAssertNil(places(596, in: book()).all["book"])
        XCTAssertNotNil(places(16, in: book(20)).all["book"])
        XCTAssertNil(places(18.5, in: book(20)).all["book"])
    }

    func testThePlaceIsShownAgain() {
        let start = places(3, in: book())
        XCTAssertEqual(start.apply(to: book()).resumeSeconds, 180)
        XCTAssertTrue(start.apply(to: book()).isInProgress)
        let end = places(16, in: book(20))
        XCTAssertEqual(end.apply(to: book(20, watched: true)).resumeSeconds, 960, "the server says finished")
        XCTAssertFalse(end.apply(to: book(20, watched: true)).isWatched)

        // At the next launch, for this profile only.
        let later = BookPlaces()
        later.open(profile: "b", in: folder)
        XCTAssertTrue(later.all.isEmpty)
        later.open(profile: "a", in: folder)
        XCTAssertEqual(later.apply(to: book(20, watched: true)).resumeSeconds, 960)
    }

    func testWhatWasDoneElsewhereCounts() {
        let start = places(3, in: book())
        XCTAssertEqual(start.apply(to: book(at: 42)).resumeSeconds, 42 * 60, "listened to on another device")
        XCTAssertTrue(start.apply(to: book(watched: true)).isWatched, "finished there")
        XCTAssertEqual(places(16, in: book(20)).apply(to: book(20)).resumeSeconds, 0, "marked as not listened there")
        // Started again: the server still says that it is finished.
        XCTAssertEqual(places(3, in: book(), wasWatched: true).apply(to: book(watched: true)).resumeSeconds, 180)
    }

    func testTheWholeApp() {
        let model = AppModel()
        model.bookPlaces.open(profile: "a", in: folder)
        model.remember([book()])
        model.bookPlaces.reached(ticks(180), in: book(), wasWatched: false)
        let film = makeItem(id: "film", type: "Movie")
        model.setHome(Home(resume: [film], nextUp: [], latest: [book()]))
        XCTAssertEqual(model.movie(id: "book")?.resumeSeconds, 180)
        XCTAssertEqual(model.resume.map(\.id), ["film", "book"], "in Continue watching")
        model.replaceEverywhere(book())
        XCTAssertEqual(model.movie(id: "book")?.resumeSeconds, 180, "what the server answers does not erase it")
        model.bookPlaces.reached(ticks(6 * 60), in: book(), wasWatched: false)
        model.setHome(Home(resume: [book(at: 6)], nextUp: [], latest: []))
        XCTAssertEqual(model.resume.map(\.resumeSeconds), [360], "the server keeps it from here")
    }
}
