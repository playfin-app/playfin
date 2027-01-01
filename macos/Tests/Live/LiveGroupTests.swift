import XCTest
@testable import Playfin

/// Watching together through the real server: two accounts, two real connections, two real players.
@MainActor
final class LiveGroupTests: LiveTestCase {
    private func gap(_ one: LivePlayer, _ other: LivePlayer) async -> Double {
        async let first = one.place()
        async let second = other.place()
        return abs(await first - (await second))
    }

    func testTwoPeopleWatchTogether() async throws {
        let (ana, bo) = (try await model(.admin), try await model(.friend))
        let film = try await item("Plain Film 01", XCTUnwrap(ana.client))
        let (anaPlayer, boPlayer) = (LivePlayer(ana, film), LivePlayer(bo, film))
        addTeardownBlock { @MainActor in
            for model in [ana, bo] { model.together.reset() }
            for player in [anaPlayer, boPlayer] { player.close() }
            // Time for the two "leave" to reach the server.
            try? await Task.sleep(for: .milliseconds(500))
        }

        // Ana watches, and shares it.
        ana.play(film, fromStart: true)
        await waitUntil(20) { anaPlayer.controller.isVideoShown }
        ana.together.playerOpened()
        anaPlayer.controller.seek(absolute: 60)
        await waitUntil { abs((anaPlayer.number("time-pos") ?? 0) - 60) < 2 }
        await ana.together.create(name: "Live", sharing: (movie: film, seconds: 60))
        await waitUntil(15) { ana.together.group != nil }
        XCTAssertEqual(ana.together.group?.name, "Live", ana.together.problem ?? "")

        // Bo finds the group and joins it: the film opens at the same place, for both.
        await bo.together.refreshGroups()
        let group = try XCTUnwrap(bo.together.groups.first { $0.name == "Live" }, bo.together.listProblem ?? "no group")
        await bo.together.join(group)
        await waitUntil(25) { boPlayer.controller.isVideoShown && !boPlayer.isPaused && !anaPlayer.isPaused }
        XCTAssertEqual(bo.playback?.movie.id, film.id, bo.together.problem ?? "")
        XCTAssertEqual(Set(bo.together.group?.participants ?? []).count, 2, "\(bo.together.group?.participants ?? [])")
        XCTAssertFalse(anaPlayer.isPaused, "the first one goes on")
        XCTAssertFalse(boPlayer.isPaused, "the second one too")
        bo.together.playerOpened()
        try await Task.sleep(for: .seconds(4))
        let together = await gap(anaPlayer, boPlayer)
        XCTAssertLessThan(together, 0.4)

        // A pause of one is a pause for both, at the same picture.
        boPlayer.controller.togglePlayPause()
        await waitUntil(8) { anaPlayer.isPaused && boPlayer.isPaused }
        XCTAssertTrue(anaPlayer.isPaused && boPlayer.isPaused, "paused by Bo")
        try await Task.sleep(for: .seconds(1))
        let paused = await gap(anaPlayer, boPlayer)
        XCTAssertLessThan(paused, 0.3)

        // A jump of the other one, then play.
        anaPlayer.controller.seek(absolute: 200)
        await waitUntil(12) { abs((boPlayer.number("time-pos") ?? 0) - 200) < 3 && abs((anaPlayer.number("time-pos") ?? 0) - 200) < 3 }
        XCTAssertEqual(boPlayer.number("time-pos") ?? 0, 200, accuracy: 3, "the jump of Ana")
        if anaPlayer.isPaused { anaPlayer.controller.togglePlayPause() }
        await waitUntil(12) { !anaPlayer.isPaused && !boPlayer.isPaused }
        XCTAssertTrue(!anaPlayer.isPaused && !boPlayer.isPaused, "they play again")

        // Bo leaves: his video stays his, and Ana sees it.
        bo.together.leave()
        await waitUntil(8) { ana.together.group?.participants.count == 1 }
        XCTAssertEqual(ana.together.group?.participants.count, 1)
        XCTAssertNil(bo.together.group)
        XCTAssertFalse(anaPlayer.isPaused)
    }

    /// His Mac goes to sleep or loses the network: he never says that he leaves. The others must not wait for him for ever.
    func testAFriendWhoDisappears() async throws {
        let ana = try await model(.admin)
        let film = try await item("Plain Film 02", XCTUnwrap(ana.client))
        let player = LivePlayer(ana, film)
        addTeardownBlock { @MainActor in
            ana.together.reset()
            player.close()
            try? await Task.sleep(for: .milliseconds(500))
        }
        ana.play(film, fromStart: true)
        await waitUntil(20) { player.controller.isVideoShown }
        ana.together.playerOpened()
        await ana.together.create(name: "Ghost", sharing: (movie: film, seconds: 0))
        await waitUntil(15) { ana.together.group != nil && !player.isPaused }

        let ghost = try await client(.viewer)
        let socket = try SyncSocket(ghost.socketRequest())
        var messages = socket.messages.makeAsyncIterator()
        _ = await messages.next()
        let groups = try await ghost.syncGroups()
        try await ghost.syncJoinGroup(groupId: XCTUnwrap(groups.first { $0.name == "Ghost" }).id)
        await waitUntil(8) { ana.together.group?.participants.count == 2 }
        XCTAssertEqual(ana.together.group?.participants.count, 2)
        socket.close()

        // Whatever happens meanwhile, Ana gets her film back.
        let start = Date()
        player.controller.seek(absolute: 100)
        await waitUntil(90) { !player.isPaused && (player.number("time-pos") ?? 0) > 101 }
        XCTAssertFalse(player.isPaused, "still waiting for someone who is gone")
        XCTAssertGreaterThan(player.number("time-pos") ?? 0, 101)
        print("LIVE: the film goes on \(Int(Date().timeIntervalSince(start))) s after the friend has disappeared, participants: \(ana.together.group?.participants ?? [])")
    }
}
