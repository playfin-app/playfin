import AppKit
import os
import SwiftUI
import XCTest
@testable import Playfin

/// Trailers, bonuses and similar titles of the detail pages.
final class RelatedContentTests: AppTestCase {
    /// The row opens on the next episode: at once near the end of a season, and far in a season of hundreds.
    @MainActor
    func testTheRowOpensOnTheNextEpisode() async throws {
        let model = AppModel()
        for (count, current) in [(300, 250), (10, 9), (10, 4)] {
            let episodes = (1...count).map { number in
                var item = makeItem(id: "e\(number)", type: "Episode")
                item.indexNumber = Int32(number)
                return item
            }
            let row = EpisodeSeasonSection(episode: episodes[current - 1], episodes: episodes)
                .padding(.horizontal, Theme.Spacing.screenMargin).environment(model)
            let view = NSHostingView(rootView: row)
            view.frame = NSRect(x: 0, y: 0, width: 1200, height: 320)
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.orderFront(nil)
            defer { window.close() }
            func scrollView(in view: NSView) -> NSScrollView? {
                view as? NSScrollView ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
            }
            func x() -> CGFloat { scrollView(in: view)?.contentView.bounds.origin.x ?? 0 }
            let stride = EpisodeRowCard.width + Shelf<EmptyView>.spacing
            let end = CGFloat(count) * stride - Shelf<EmptyView>.spacing + 2 * Theme.Spacing.screenMargin - 1200
            let expected = min(CGFloat(current) * stride, end)
            await waitUntil(0.7) { abs(x() - expected) < 2 }
            XCTAssertEqual(x(), expected, accuracy: 2, "episode \(current) of \(count), before the last resort of 0.8 s")
        }
    }

    /// The copy on this Mac is older than what the server says: the row goes to the right place all the same, unless it was moved.
    @MainActor
    func testTheRowFollowsTheSeasonReadAgain() async throws {
        let model = AppModel()
        func episodes(_ count: Int) -> [Movie] { (1...count).map { makeItem(id: "e\($0)", type: "Episode") } }
        func row(_ current: String, _ count: Int) -> some View {
            EpisodeSeasonSection(episode: makeItem(id: current, type: "Episode"), episodes: episodes(count))
                .padding(.horizontal, Theme.Spacing.screenMargin).environment(model)
        }
        let stride = EpisodeRowCard.width + Shelf<EmptyView>.spacing
        // Not in the copy; then in the copy, but the season has grown since.
        for (current, before, after, place) in [("e11", 10, 20, 11), ("e8", 9, 20, 8)] {
            let view = NSHostingView(rootView: AnyView(row(current, before)))
            view.frame = NSRect(x: 0, y: 0, width: 1200, height: 320)
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.orderFront(nil)
            defer { window.close() }
            func scrollView(in view: NSView) -> NSScrollView? {
                view as? NSScrollView ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
            }
            func x() -> CGFloat { scrollView(in: view)?.contentView.bounds.origin.x ?? 0 }
            try await Task.sleep(nanoseconds: 300_000_000)
            view.rootView = AnyView(row(current, after))
            await waitUntil(0.7) { abs(x() - CGFloat(place) * stride) < 2 }
            XCTAssertEqual(x(), CGFloat(place) * stride, accuracy: 2, current)
        }
        let scroller = ShelfScroller()
        XCTAssertTrue(scroller.isStillOpening)
        let moved = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 50))
        moved.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 2000, height: 50))
        scroller.attach(moved)
        scroller.scroll(by: 1)
        XCTAssertFalse(scroller.isStillOpening, "it stays where the user put it")
    }

    /// The page of an episode really shows its season: the first version never asked for it.
    @MainActor
    func testThePageOfAnEpisodeAsksForItsSeason() async throws {
        let (model, requests) = try await connectedModel { line in
            guard line.contains("/Shows/show/Episodes") else { return nil }
            let items = (1...3).map { #"{"Id":"e\#($0)","Name":"\#($0)","Type":"Episode","SeriesId":"show","SeasonId":"s1","IndexNumber":\#($0)}"# }
            return (200, #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":3}"#)
        }
        var episode = makeItem(id: "e1", type: "Episode")
        (episode.seriesId, episode.seasonId) = ("show", "s1")
        var shown: [[String]] = []
        await model.loadSeason(of: episode) { shown.append($0.map(\.id)) }
        XCTAssertEqual(shown.last, ["e1", "e2", "e3"])
        await model.loadSeason(of: makeItem(id: "film", type: "Movie")) { _ in XCTFail("a film has no season") }

        requests.withLock { $0 = [] }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MovieDetailView(movie: episode).environment(model))
        window.orderFront(nil)
        defer { window.close() }
        await waitUntil { requests.withLock { $0.contains { $0.contains("/Shows/show/Episodes") } } }
        XCTAssertTrue(requests.withLock { $0.contains { $0.contains("/Shows/show/Episodes") } })
    }

    private func extra(_ id: String, _ kind: String) -> ItemExtra {
        ItemExtra(item: makeItem(id: id, type: kind == "Trailer" ? "Trailer" : "Video"), kind: kind)
    }

    func testATrailerOfTheServerComesBeforeAWebsite() {
        let link = TrailerLink(url: "https://example.com/t", name: nil)
        let both = RelatedContent(extras: ItemExtras(trailers: [extra("t1", "Trailer")], trailerLinks: [link], features: []), similar: [])
        XCTAssertEqual(both.trailer, .item(makeItem(id: "t1", type: "Trailer")))
        XCTAssertTrue(both.extras.isEmpty, "the only trailer is already the button")

        let web = RelatedContent(extras: ItemExtras(trailers: [], trailerLinks: [link], features: []), similar: [])
        XCTAssertEqual(web.trailer, URL(string: "https://example.com/t").map { .link($0) })
        XCTAssertNil(RelatedContent(extras: ItemExtras(trailers: [], trailerLinks: [], features: []), similar: []).trailer)
    }

    func testOtherTrailersShowWithTheBonuses() {
        let content = RelatedContent(
            extras: ItemExtras(trailers: [extra("t1", "Trailer"), extra("t2", "Trailer")], trailerLinks: [], features: [extra("s1", "Scene")]),
            similar: []
        )
        XCTAssertEqual(content.extras.map(\.item.id), ["t1", "t2", "s1"])
    }

    func testBonusNames() {
        XCTAssertEqual(ExtraKind.label("DeletedScene"), "Deleted scene")
        XCTAssertNil(ExtraKind.label("Sample"))
        XCTAssertNil(ExtraKind.label(nil))
    }

    @MainActor
    private func model(answering handler: @escaping @Sendable (String) -> (Int, String)) async throws -> (AppModel, MockHttpServer, URL) {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-related-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let server = try await MockHttpServer.start(handler: { handler($0.components(separatedBy: "\r\n").first ?? "") })
        return (makeLibraryModel(server: server, tempDir: tempDir), server, tempDir)
    }

    @MainActor
    func testAMoviePageLoadsEverythingOnce() async throws {
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let (model, server, dir) = try await model { line in
            lines.withLock { $0.append(line) }
            if line.contains("/Similar") { return (200, #"{"Items":[{"Id":"other","Name":"Other","Type":"Movie"}],"TotalRecordCount":1}"#) }
            if line.contains("/SpecialFeatures") { return (200, #"[{"Id":"s1","Name":"Bonus","Type":"Video","ExtraType":"Interview"}]"#) }
            if line.contains("/LocalTrailers") { return (200, #"[{"Id":"t1","Name":"Trailer","Type":"Trailer","ExtraType":"Trailer"}]"#) }
            return (200, #"{"Items":[{"Id":"film"}]}"#)
        }
        defer { server.stop(); try? FileManager.default.removeItem(at: dir) }

        let content = await model.relatedContent(for: makeItem(id: "film", type: "Movie"))
        XCTAssertEqual(content.similar.map(\.id), ["other"])
        XCTAssertEqual(content.extras.map(\.item.id), ["s1"])
        XCTAssertNotNil(model.movie(id: "other"), "its page opens without waiting")
        let count = lines.withLock { $0.count }
        _ = await model.relatedContent(for: makeItem(id: "film", type: "Movie"))
        XCTAssertEqual(lines.withLock { $0.count }, count, "the second opening asks nothing")

        // The trailer plays in the app.
        guard case .item(let trailer) = content.trailer else { return XCTFail("trailer expected") }
        model.play(trailer, fromStart: true)
        XCTAssertTrue(try XCTUnwrap(model.playback).url.contains("/Videos/t1/stream"))
    }

    @MainActor
    func testAnEpisodeDoesNotAskForSimilarTitles() async throws {
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        let (model, server, dir) = try await model { line in
            lines.withLock { $0.append(line) }
            return line.contains("/Items/ep/") ? (200, "[]") : (200, #"{"Items":[]}"#)
        }
        defer { server.stop(); try? FileManager.default.removeItem(at: dir) }
        let content = await model.relatedContent(for: makeItem(id: "ep", type: "Episode"))
        XCTAssertEqual(content, RelatedContent())
        XCTAssertFalse(lines.withLock { $0.contains { $0.contains("/Similar") } })
    }

    /// Offline, or with a server in trouble: the page simply does not show these rows, and tries again later.
    @MainActor
    func testAFailureIsNotRemembered() async throws {
        let failing = OSAllocatedUnfairLock(initialState: true)
        let (model, server, dir) = try await model { line in
            if failing.withLock({ $0 }) { return (500, "") }
            return line.contains("/Similar") ? (200, #"{"Items":[{"Id":"other","Name":"Other"}]}"#)
                : line.contains("/Items/film/") ? (200, "[]") : (200, #"{"Items":[]}"#)
        }
        defer { server.stop(); try? FileManager.default.removeItem(at: dir) }
        let movie = makeItem(id: "film", type: "Movie")
        let failed = await model.relatedContent(for: movie)
        XCTAssertEqual(failed, RelatedContent())
        failing.withLock { $0 = false }
        let loaded = await model.relatedContent(for: movie)
        XCTAssertEqual(loaded.similar.map(\.id), ["other"])
    }

    @MainActor
    func testAnExpiredSessionIsSeenOnAPage() async throws {
        for refused in ["/Similar", "/SpecialFeatures", "/LocalTrailers"] {
            let (model, server, dir) = try await model { line in
                if line.contains(refused) { return (401, "") }
                return line.contains("/Items/film/") && !line.contains("/Similar") ? (200, "[]") : (200, #"{"Items":[]}"#)
            }
            defer { server.stop(); try? FileManager.default.removeItem(at: dir) }
            _ = await model.relatedContent(for: makeItem(id: "film", type: "Movie"))
            XCTAssertNil(model.client, refused)
            XCTAssertEqual(model.loginError, AppModel.sessionExpiredMessage, refused)
        }
    }

    /// The server in trouble for a moment: an episode asked for nothing more until the app was opened again.
    @MainActor
    func testAnIncompleteAnswerIsAskedForAgain() async throws {
        let failing = OSAllocatedUnfairLock(initialState: true)
        let (model, server, dir) = try await model { line in
            if line.contains("/SpecialFeatures") {
                return failing.withLock { $0 } ? (500, "") : (200, #"[{"Id":"s1","Name":"Bonus","Type":"Video","ExtraType":"Interview"}]"#)
            }
            return line.contains("/LocalTrailers") ? (200, "[]") : (200, #"{"Items":[]}"#)
        }
        defer { server.stop(); try? FileManager.default.removeItem(at: dir) }
        let episode = makeItem(id: "ep", type: "Episode")
        let first = await model.relatedContent(for: episode)
        XCTAssertTrue(first.extras.isEmpty)
        failing.withLock { $0 = false }
        let second = await model.relatedContent(for: episode)
        XCTAssertEqual(second.extras.map(\.item.id), ["s1"])
    }

    /// Library → A → suggestion B → suggestion C: "Back" leads to A, then to the library.
    func testSuggestionsDoNotPileUp() {
        let a = OpenedPage(route: .movie("a"))
        let b = OpenedPage(route: .movie("b"), isSuggestion: true)
        XCTAssertNil(OpenedPage.replacedPage(in: [a], bySuggestion: true), "the title one started from stays")
        XCTAssertEqual(OpenedPage.replacedPage(in: [a, b], bySuggestion: true), b.id)
        XCTAssertNil(OpenedPage.replacedPage(in: [a, b], bySuggestion: false), "an actor opened from a suggestion leads back to it")
        XCTAssertNil(OpenedPage.replacedPage(in: [a, b, OpenedPage(route: .person(id: "p", name: "P"))], bySuggestion: true))
        XCTAssertNil(OpenedPage.replacedPage(in: [], bySuggestion: true))

        // Two suggestions opened quickly, or a swipe during the fade: "Back" must uncover A.
        let c = OpenedPage(route: .movie("c"), isSuggestion: true)
        let d = OpenedPage(route: .movie("d"), isSuggestion: true)
        XCTAssertEqual(OpenedPage.closing([b.id, c.id], in: [a, b, c, d]), [a, d])
        XCTAssertEqual(OpenedPage.closing([b.id], in: [a, b]), [a, b], "gone back to before it was closed: it is the current page")
    }

    /// The same thing in the real main view: how many pages it keeps, and where "Back" leads.
    @MainActor
    func testBackFromAnySuggestionLeadsToTheStart() async throws {
        let (model, server, dir) = try await model { _ in (200, #"{"Items":[],"TotalRecordCount":0}"#) }
        defer { server.stop(); try? FileManager.default.removeItem(at: dir) }
        model.remember(["a", "b", "c", "d"].map { makeItem(id: $0, type: "Movie") })
        model.selectedSection = .favorites
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LibraryView().environment(model))
        window.orderFront(nil)
        defer { window.close() }

        func pageCount(_ view: NSView?) -> Int {
            guard let view else { return 0 }
            return (view is PageHostView ? 1 : 0) + view.subviews.reduce(0) { $0 + pageCount($1) }
        }
        func pages(become count: Int) async -> Int {
            for _ in 0..<300 where pageCount(window.contentView) != count { try? await Task.sleep(nanoseconds: 10_000_000) }
            return pageCount(window.contentView)
        }
        // The first page of the section is one too.
        let first = await pages(become: 1)
        XCTAssertEqual(first, 1)
        model.openPage(.movie("a"))
        let start = await pages(become: 2)
        XCTAssertEqual(start, 2)
        for id in ["b", "c", "d"] {
            model.openPage(.movie(id), suggestion: true)
            let during = await pages(become: id == "b" ? 3 : 4) // the replaced page stays under the fade
            XCTAssertGreaterThanOrEqual(during, 3)
            let after = await pages(become: 3)
            XCTAssertEqual(after, 3, "start + one suggestion, not one page per suggestion")
        }
        model.requestGoBack()
        let back = await pages(become: 2)
        XCTAssertEqual(back, 2, "one click: the title one started from")
        model.requestGoBack()
        let root = await pages(become: 1)
        XCTAssertEqual(root, 1, "a second one: the section")
    }
}
