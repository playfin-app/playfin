import XCTest
@testable import Playfin

/// Where a video was stopped, as the real server sees it.
@MainActor
final class LiveResumeTests: LiveTestCase {
    /// The app shows where it stopped before the server answers, and without it: both must say the same.
    func testTheAppAndTheServerAgree() async throws {
        let client = try await client(.admin)
        for (name, kind) in [("Plain Film 03", "film"), ("Chapter One", "episode")] {
            let item = try await fresh(name, client)
            let length = Double(item.runTimeTicks ?? 0) / ticksPerSecond
            XCTAssertGreaterThan(length, 300, name)
            for part in [0.01, 0.04, 0.06, 0.5, 0.89, 0.91, 0.99, 1] {
                try await client.markAsUnplayed(itemId: item.id)
                let target = PlaybackTarget(itemId: item.id, sourceId: nil, sessionId: nil, method: .directPlay)
                try await client.reportPlaybackStart(target: target, positionTicks: 0)
                try await client.reportPlaybackStopped(target: target, positionTicks: ticks(length * part))
                let (server, app) = (try await client.itemDetails(itemId: item.id), item.stopped(atTicks: ticks(length * part)))
                XCTAssertEqual(server.isWatched, app.isWatched, "\(kind) at \(part): watched?")
                XCTAssertEqual(server.resumeSeconds, app.resumeSeconds, accuracy: 1, "\(kind) at \(part): place")
            }
        }
    }

    /// Jellyfin counts an audiobook in minutes: nothing is kept of the first five, and it is finished when less than five are left,
    /// whatever its length. The app keeps the place meanwhile (`core/src/progress.rs`), until the server answers.
    func testWhatTheServerKeepsOfAnAudiobook() async throws {
        let client = try await client(.admin)
        let book = try await fresh("Book with Chapters", client)
        for (minutes, place, isWatched) in [(4.0, 0.0, false), (6, 6, false), (14, 14, false), (16, 0, true)] {
            try await client.markAsUnplayed(itemId: book.id)
            let target = PlaybackTarget(itemId: book.id, sourceId: nil, sessionId: nil, method: .directPlay)
            try await client.reportPlaybackStart(target: target, positionTicks: 0)
            try await client.reportPlaybackStopped(target: target, positionTicks: ticks(minutes * 60))
            let server = try await client.itemDetails(itemId: book.id)
            XCTAssertEqual(server.resumeSeconds, place * 60, accuracy: 1, "\(minutes) min of 20")
            XCTAssertEqual(server.isWatched, isWatched, "\(minutes) min of 20")
        }
    }

    /// Stopped in the middle, then opened again from another Mac.
    func testAFilmGoesOnWhereItWasStopped() async throws {
        let model = try await model(.admin)
        let film = try await fresh("Plain Film 04", XCTUnwrap(model.client))
        let live = LivePlayer(model, film)
        defer { live.close() }
        model.play(film, fromStart: true)
        await waitUntil(20) { live.controller.isVideoShown }
        await live.jump(to: 200)
        let stopped = live.seconds
        live.close()

        let other = try await self.model(.admin)
        let client = try XCTUnwrap(other.client)
        var found = film
        for _ in 0..<50 where abs(found.resumeSeconds - stopped) > 2 {
            try await Task.sleep(for: .milliseconds(100))
            found = try await client.itemDetails(itemId: film.id)
        }
        XCTAssertEqual(found.resumeSeconds, stopped, accuracy: 2)
        let home = try await client.home()
        XCTAssertTrue(home.resume.contains { $0.id == film.id }, "in Continue watching")
        let again = LivePlayer(other, found)
        defer { again.close() }
        other.play(found)
        await waitUntil(20) { again.controller.isVideoShown }
        XCTAssertEqual(again.seconds, stopped, accuracy: 4)
    }

    /// To the very end: the episode is watched, the next one starts, and the home offers it.
    func testTheNextEpisodeStarts() async throws {
        let model = try await model(.friend)
        let client = try XCTUnwrap(model.client)
        // The two seasons have the same titles.
        let found = try await item("Chapter One", client)
        let series = try XCTUnwrap(found.seriesId)
        let seasons = try await client.seasons(seriesId: series)
        let season = try XCTUnwrap(seasons.first { $0.indexNumber == 1 })
        let episodes = try await client.episodes(seriesId: series, seasonId: season.id)
        for episode in episodes { try await client.markAsUnplayed(itemId: episode.id) }
        let (first, second) = (episodes[0], episodes[1])
        let live = LivePlayer(model, first)
        defer { live.close() }
        model.play(first, fromStart: true)
        await waitUntil(20) { live.controller.isVideoShown && model.upNext != nil }
        XCTAssertEqual(model.upNext?.id, second.id)
        await live.jump(to: 180)
        live.controller.seek(absolute: live.controller.duration - 2)
        await waitUntil(20) { model.playback?.movie.id == second.id && live.controller.isVideoShown && live.seconds < 60 }
        XCTAssertEqual(model.playback?.movie.id, second.id)
        XCTAssertLessThan(live.seconds, 10, "from its beginning")
        var watched = first
        for _ in 0..<50 where !watched.isWatched {
            try await Task.sleep(for: .milliseconds(100))
            watched = try await client.itemDetails(itemId: first.id)
        }
        XCTAssertTrue(watched.isWatched)
        XCTAssertEqual(watched.resumeSeconds, 0)
    }
}
