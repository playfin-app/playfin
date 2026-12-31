import os
import SwiftUI
import XCTest
@testable import Playfin

/// Filters by years, rating and picture, and "Surprise me".
@MainActor
final class MediaFilterTests: AppTestCase {
    private func film(_ id: String, year: Int32? = nil, rating: Float? = nil, width: Int32? = nil, height: Int32? = nil) -> Movie {
        var movie = tinyMovie(id, name: id)
        movie.productionYear = year
        movie.communityRating = rating
        movie.width = width
        movie.height = height
        return movie
    }

    func testFiltersOfAGrid() {
        let items = [
            film("old", year: 1999, rating: 8.7, width: 1920, height: 1080),
            film("uhd", year: 2010, rating: 7.99, width: 3840, height: 1600),
            film("wide", year: 2019, rating: 8, width: 3996, height: 2160),
            film("unknown")
        ]
        func ids(_ filters: MediaFilters, hdr: Set<String> = []) -> [String] {
            GridContentBuilder.build(items: items, query: GridQuery(media: filters), hdrIds: hdr).filtered.map(\.id)
        }
        XCTAssertEqual(ids(MediaFilters()), ["old", "uhd", "wide", "unknown"])
        XCTAssertEqual(ids(MediaFilters(decade: 2010)), ["uhd", "wide"])
        XCTAssertEqual(ids(MediaFilters(minimumRating: 8)), ["old", "wide"], "no rating is not a good rating")
        XCTAssertEqual(ids(MediaFilters(picture: .uhd)), ["uhd", "wide"], "wide films have fewer lines")
        XCTAssertEqual(ids(MediaFilters(picture: .hdr), hdr: ["old", "elsewhere"]), ["old"])
        XCTAssertEqual(ids(MediaFilters(decade: 2010, minimumRating: 8, picture: .uhd)), ["wide"])
        XCTAssertEqual(
            FilterNames.active(status: "Unwatched", genre: "Drama", media: MediaFilters(decade: 1990, minimumRating: 7, picture: .uhd)),
            ["Unwatched", "Drama", "1990s", "★ 7 and more", "4K"], "the button names what it hides"
        )
        XCTAssertEqual(FilterNames.active(status: nil, genre: nil, media: MediaFilters()), [])

        let choices = MediaFilters.Choices(items: items)
        XCTAssertEqual(choices.decades, [2010, 1990])
        XCTAssertTrue(choices.hasRatings && choices.hasFilms)
        XCTAssertTrue(MediaFilters.Choices(items: [film("unknown")]).isEmpty, "nothing to choose: no menu")
        var series = film("s", year: 2001, width: 1920)
        series.itemType = "Series"
        XCTAssertFalse(MediaFilters.Choices(items: [series]).hasFilms)
    }

    func testTheFiltersAreRememberedForEachLibrary() {
        let filters = MediaFilters(decade: 1980, minimumRating: 7, picture: .hdr)
        LibraryPreferences(media: filters).save(libraryId: "remembered")
        XCTAssertEqual(LibraryPreferences.load(libraryId: "remembered").media, filters)
        XCTAssertEqual(LibraryPreferences.load(libraryId: "another").media, MediaFilters())
        LibraryPreferences().save(libraryId: "remembered")
        XCTAssertEqual(LibraryPreferences.load(libraryId: "remembered").media.isActive, false)
    }

    func testSurpriseMe() {
        var seen = film("seen")
        seen.userData = UserData(playbackPositionTicks: 0, played: true, playedPercentage: nil)
        let items = [seen, film("a"), film("b")]
        for _ in 0..<50 {
            XCTAssertEqual(Surprise.pick(from: items, except: "a")?.id, "b", "neither the last one nor one already watched")
        }
        XCTAssertEqual(Surprise.pick(from: [seen], except: "seen")?.id, "seen", "the only one there is")
        XCTAssertNil(Surprise.pick(from: [], except: nil))
    }

    func testHDRFilmsAreAskedForOnceAndAFailureIsNotAnEmptyLibrary() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-hdr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = OSAllocatedUnfairLock(initialState: (count: 0, fails: true))
        let (latch, waits) = (AsyncLatch(), OSAllocatedUnfairLock(initialState: false))
        let server = try await MockHttpServer.start(handler: { request in
            guard request.contains("fields=MediaSources") else { return (200, #"{"Items":[]}"#) }
            let fails = state.withLock { $0.count += 1; return $0.fails }
            if waits.withLock({ $0 }) { latch.requestReceived() }
            return fails ? (500, "") : (200, #"{"Items":[{"Id":"a","MediaSources":[{"MediaStreams":[{"Type":"Video","VideoRange":"HDR"}]}]}]}"#)
        })
        defer { server.stop() }
        let model = makeLibraryModel(server: server, tempDir: dir)
        var filters = MediaFilters(decade: 1990)
        let binding = Binding(get: { filters }, set: { filters = $0 })
        let none = await model.hdrIds(for: binding, in: "lib")
        XCTAssertEqual(none, [])
        XCTAssertEqual(state.withLock { $0.count }, 0, "not asked for by the other filters")

        filters.picture = .hdr
        let failed = await model.hdrIds(for: binding, in: "lib")
        XCTAssertNil(failed)
        XCTAssertEqual(filters, MediaFilters(decade: 1990), "the filter that cannot be applied is removed")
        XCTAssertNotNil(model.offlineAlertMessage)

        state.withLock { $0.fails = false }
        filters.picture = .hdr
        for _ in 0..<2 {
            let ids = await model.hdrIds(for: binding, in: "lib")
            XCTAssertEqual(ids, ["a"])
        }
        XCTAssertEqual(state.withLock { $0.count }, 2)

        // The profile is closed during the question: its choice is not forgotten, and the next one gets no message.
        model.hdrIdsCache = [:]
        model.offlineAlertMessage = nil
        state.withLock { $0.fails = true }
        waits.withLock { $0 = true }
        let asking = Task { await model.hdrIds(for: binding, in: "lib") }
        try await latch.waitForRequest()
        model.reset()
        latch.unblock()
        let late = await asking.value
        XCTAssertNil(late)
        XCTAssertEqual(filters.picture, .hdr)
        XCTAssertNil(model.offlineAlertMessage)
    }
}
