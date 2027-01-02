import XCTest
@testable import Playfin

/// The network goes away and comes back while something is watched.
@MainActor
final class LiveConnectionTests: LiveTestCase {
    private func position(_ id: String, near expected: Double) async throws -> Double {
        let other = try await client(.admin)
        var found = 0.0
        for _ in 0..<80 {
            found = try await other.itemDetails(itemId: id).resumeSeconds
            if abs(found - expected) < 2 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return found
    }

    /// Two seconds without a network: the video goes on by itself, past what it had in advance, and where the user jumps meanwhile.
    func testAShortCut() async throws {
        let cable = try cable()
        let model = try await model(.admin, through: cable)
        let film = try await fresh("Plain Film 05", XCTUnwrap(model.client))
        let live = LivePlayer(model, film)
        defer { live.close() }
        cable.speed = 400_000
        model.play(film, fromStart: true)
        await waitUntil(20) { live.controller.isVideoShown && live.seconds > 1 }
        let ahead = live.number("demuxer-cache-time") ?? 0
        XCTAssertLessThan(ahead, 200, "not the whole film")
        cable.cut()
        live.controller.seek(absolute: 300)
        try await Task.sleep(for: .seconds(2))
        cable.plugBack()
        let start = Date()
        await waitUntil(40) { live.seconds > 301 && !live.isPaused }
        XCTAssertGreaterThan(live.seconds, 301, "the video does not go on")
        XCTAssertNil(model.offlineAlertMessage)
        print("LIVE: after a short cut, the film goes on in \(Int(Date().timeIntervalSince(start))) s (it had \(Int(ahead)) s in advance)")
    }

    /// The server goes away, the user closes the video: the place reaches the server once it is back.
    func testThePlaceIsSentOnceTheServerIsBack() async throws {
        let cable = try cable()
        let model = try await model(.admin, through: cable)
        let film = try await fresh("Plain Film 06", XCTUnwrap(model.client))
        let live = LivePlayer(model, film)
        defer { live.close() }
        model.play(film, fromStart: true)
        await waitUntil(20) { live.controller.isVideoShown }
        await live.jump(to: 150)
        cable.cut()
        let stopped = live.seconds
        live.close()
        await waitUntil(15) { model.downloads.pendingPositions[film.id] != nil }
        XCTAssertNotNil(model.downloads.pendingPositions[film.id], "kept on this Mac")
        XCTAssertEqual(model.movie(id: film.id)?.resumeSeconds ?? 0, stopped, accuracy: 2, "and shown meanwhile")

        cable.plugBack()
        await model.retryConnection()
        XCTAssertFalse(model.isServerUnreachable)
        let found = try await position(film.id, near: stopped)
        XCTAssertEqual(found, stopped, accuracy: 2)
        await waitUntil { model.downloads.pendingPositions.isEmpty }
        XCTAssertTrue(model.downloads.pendingPositions.isEmpty, "nothing left to send")
    }

    /// The session is ended elsewhere during a film: its place is not lost, once signed in again.
    func testASessionEndedDuringAFilm() async throws {
        let model = try await model(.admin)
        let former = try XCTUnwrap(model.client)
        let film = try await fresh("Plain Film 07", former)
        let live = LivePlayer(model, film)
        defer { live.close() }
        model.play(film, fromStart: true)
        await waitUntil(20) { live.controller.isVideoShown }
        await live.jump(to: 180)
        let code = try await ask("POST", "/Sessions/Logout", as: former)
        XCTAssertEqual(code, 204)
        let stopped = live.seconds
        live.close()
        await waitUntil(15) { model.downloads.pendingPositions[film.id] != nil }
        XCTAssertNotNil(model.downloads.pendingPositions[film.id])

        let again = try await self.model(.admin)
        await again.sendOfflineReports(try XCTUnwrap(again.client))
        let found = try await position(film.id, near: stopped)
        XCTAssertEqual(found, stopped, accuracy: 2)
    }
}
