import AppKit
import Network
import os
import XCTest
@testable import Playfin

/// Watching the same video at the same time as other people.
@MainActor
final class WatchTogetherTests: AppTestCase {
    /// The web socket, without a network.
    private final class FakeConnection: SyncConnection {
        let messages: AsyncStream<String>
        private let continuation: AsyncStream<String>.Continuation
        private(set) var sent: [String] = []
        private(set) var isClosed = false

        init() { (messages, continuation) = AsyncStream.makeStream(of: String.self) }
        func send(_ text: String) { sent.append(text) }
        func close() { isClosed = true; continuation.finish() }
        func say(_ text: String) { continuation.yield(text) }
        func drop() { continuation.finish() }
    }

    /// Someone's Playfin: its model, its connection, and a real player when the test needs one.
    @MainActor
    private final class Person {
        let model: AppModel
        var connections: [FakeConnection] = []
        var player: RealPlayer?
        private var glue: Task<Void, Never>?

        init(_ model: AppModel) {
            self.model = model
            model.together.reconnectionDelays = [0.02, 0.02]
            model.together.makeConnection = { [unowned self] _ in
                let connection = FakeConnection()
                connection.say(#"{"MessageType":"ForceKeepAlive","Data":60}"#)
                self.connections.append(connection)
                return connection
            }
        }

        /// Does what the view of the player does: gives each new item to mpv.
        func openPlayer(_ movie: Movie) -> RealPlayer {
            let player = RealPlayer(movie: movie)
            self.player = player
            model.videoController = player.controller
            glue = Task { [weak self] in
                while !Task.isCancelled {
                    if let playback = self?.model.playback, playback.url != player.view.currentURL {
                        player.controller.resetForNewItem()
                        player.view.play(playback)
                    }
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
            }
            return player
        }

        func close() {
            glue?.cancel()
            player?.close()
        }

        func place() async -> Double { await player?.view.readPlace()?.seconds ?? -1 }
    }

    private var log = OSAllocatedUnfairLock<[(line: String, body: String)]>(initialState: [])
    /// Actions that the server refuses.
    private let refused = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    /// The first request to join a group waits there.
    private let joinGate = OSAllocatedUnfairLock<AsyncLatch?>(initialState: nil)

    /// `video`: file given for every item.
    private func start(people: Int = 1, video: Data? = nil) async throws -> [Person] {
        let log = OSAllocatedUnfairLock<[(line: String, body: String)]>(initialState: [])
        self.log = log
        let (refused, joinGate) = (refused, joinGate)
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: " HTTP/").first ?? ""
            log.withLock { $0.append((line, request.components(separatedBy: "\r\n\r\n").dropFirst().joined())) }
            if line.hasPrefix("GET /GetUtcTime") {
                // This server is an hour ahead.
                let format = ISO8601DateFormatter()
                format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let now = format.string(from: Date().addingTimeInterval(3600))
                return (200, #"{"RequestReceptionTime":"\#(now)","ResponseTransmissionTime":"\#(now)"}"#)
            }
            if line.hasPrefix("GET /SyncPlay/List") {
                return (200, #"[{"GroupId":"g","GroupName":"Friday","Participants":["Ana","Bo"]}]"#)
            }
            if line.contains("ids="), let id = line.components(separatedBy: "ids=").last?.components(separatedBy: "&").first {
                return (200, #"{"Items":[{"Id":"\#(id)","Name":"\#(id)","Type":"Movie"}],"TotalRecordCount":1}"#)
            }
            if line == "POST /SyncPlay/Join", let gate = joinGate.withLock({ gate in defer { gate = nil }; return gate }) { gate.requestReceived() }
            if refused.withLock({ $0.contains(line) }) { return (500, "") }
            return line.hasPrefix("POST") ? (204, "") : (200, #"{"Items":[],"TotalRecordCount":0}"#)
        }, file: { request in request.hasPrefix("GET /Videos/") && !request.contains("Trickplay") ? video : nil })
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-together-\(UUID().uuidString)")
        let persons = (0..<people).map { _ in Person(makeLibraryModel(server: server, tempDir: dir)) }
        addTeardownBlock { @MainActor in
            for person in persons {
                person.model.together.reset()
                person.close()
            }
            server.stop()
            try? FileManager.default.removeItem(at: dir)
        }
        return persons
    }

    private func join(_ person: Person) async {
        await person.model.together.join(SyncGroup(id: "g", name: "Friday", participants: []))
        person.connections.last?.say(
            #"{"MessageType":"SyncPlayGroupUpdate","Data":{"Type":"GroupJoined","Data":{"GroupId":"g","GroupName":"Friday","Participants":["Ana","Me"]}}}"#
        )
        await waitUntil { person.model.together.group != nil }
    }

    /// Time of the server, in milliseconds.
    private func serverNow(_ later: Double = 0) -> Int64 { Int64((Date().timeIntervalSince1970 + 3600 + later) * 1000) }
    private func posts(_ action: String) -> [String] { log.withLock { $0.filter { $0.line == "POST /SyncPlay/\(action)" }.map(\.body) } }
    private func queue(_ ids: [String], at index: Int32 = 0, seconds: Double = 0, isNew: Bool = true) -> SyncMessage {
        .queue(
            items: ids.map { SyncQueueItem(itemId: $0, entryId: "entry-\($0)") }, index: index, startTicks: ticks(seconds), isNew: isNew, updatedMs: serverNow()
        )
    }
    private func command(_ kind: SyncCommandKind, _ id: String = "film", at seconds: Double, in delay: Double = 0, emitted: Int64? = nil) -> SyncMessage {
        .command(kind: kind, entryId: "entry-\(id)", positionTicks: ticks(seconds), whenMs: serverNow(delay), emittedMs: emitted ?? serverNow())
    }

    // MARK: Groups

    func testJoiningAndLeavingAGroup() async throws {
        let person = try await start()[0]
        let together = person.model.together
        await together.refreshGroups()
        XCTAssertEqual(together.groups.map(\.name), ["Friday"])
        await join(person)
        XCTAssertEqual(together.group?.participants, ["Ana", "Me"])
        XCTAssertEqual(posts("Join").count, 1)
        XCTAssertFalse(together.isActive, "nothing is being watched yet: the player stays free")
        let connection = try XCTUnwrap(person.connections.last)
        await waitUntil { connection.sent.contains(#"{"MessageType":"KeepAlive"}"#) }
        XCTAssertTrue(connection.sent.contains(#"{"MessageType":"KeepAlive"}"#))
        together.receive(.personJoined(name: "Bo"))
        together.receive(.personLeft(name: "Ana"))
        XCTAssertEqual(together.group?.participants, ["Me", "Bo"])

        together.leave()
        XCTAssertNil(together.group)
        XCTAssertNil(together.problem)
        XCTAssertTrue(connection.isClosed)
        await waitUntil { !self.posts("Leave").isEmpty }
        XCTAssertEqual(posts("Leave").count, 1)
    }

    func testALostConnectionIsOpenedAgain() async throws {
        let person = try await start()[0]
        let together = person.model.together
        await join(person)
        person.connections[0].drop()
        await waitUntil { person.connections.count == 2 && self.posts("Join").count == 2 }
        XCTAssertEqual(posts("Join").count, 2, "the server then says again what the group is doing")
        XCTAssertNotNil(together.group)

        // No answer any more, several times in a row.
        together.makeConnection = { _ in
            let connection = FakeConnection()
            connection.drop()
            return connection
        }
        person.connections[1].drop()
        await waitUntil { together.group == nil }
        XCTAssertNil(together.group)
        XCTAssertNotNil(together.problem)
    }

    func testAnotherProfileLeavesTheGroup() async throws {
        let person = try await start()[0]
        await join(person)
        person.model.reset()
        XCTAssertNil(person.model.together.group)
        XCTAssertNil(person.model.together.problem)
        await waitUntil { !self.posts("Leave").isEmpty }
        XCTAssertEqual(posts("Leave").count, 1)
    }

    // MARK: Two real players

    func testTwoPlayersStayTogether() async throws {
        let people = try await start(people: 2, video: try await TestVideo.make(seconds: 40, sound: true))
        let players = people.map { $0.openPlayer(makeItem(id: "film", type: "Movie")) }
        for person in people { await join(person) }
        func tell(_ message: SyncMessage) { for person in people { person.model.together.receive(message) } }
        func gap() async -> Double {
            async let first = people[0].place()
            async let second = people[1].place()
            return abs(await first - (await second))
        }

        // The item opens, paused, at the place of the group: each player says that it is ready.
        tell(queue(["film", "next"], seconds: 5))
        await waitUntil(20) { self.posts("Ready").count == 2 }
        XCTAssertEqual(posts("Ready").count, 2)
        XCTAssertTrue(posts("Ready").allSatisfy { $0.contains(#""IsPlaying":false"#) && $0.contains(#""PlaylistItemId":"entry-film""#) })
        for player in players {
            XCTAssertEqual(player.view.mpvProperty("pause"), "yes")
            XCTAssertEqual(Double(player.view.mpvProperty("time-pos")) ?? 0, 5, accuracy: 0.2)
        }

        // They start at the time given by the server, whose clock is an hour ahead.
        tell(command(.play, at: 5, in: 0.6))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(players[0].view.mpvProperty("pause"), "yes", "not yet")
        try await Task.sleep(nanoseconds: 1_800_000_000)
        let afterStart = await gap()
        XCTAssertLessThan(afterStart, 0.15)
        let place = await people[0].place()
        XCTAssertEqual(place, 6.5, accuracy: 0.3)

        // One of them falls behind by a second and a half: it catches up without a jump.
        players[1].view.seek(absolute: place - 1.5)
        await waitUntil(4) { Double(players[1].view.mpvProperty("speed")) ?? 1 > 1.01 }
        XCTAssertGreaterThan(Double(players[1].view.mpvProperty("speed")) ?? 1, 1.01)
        XCTAssertEqual(players[1].controller.playbackSpeed, 1, "nothing to see in the interface")
        // Far behind: a jump. AVFoundation (see `SoundDeviceTests.length`) starts the sound a third of a second later: what is left
        // is made up for by the speed, which takes four seconds.
        let isSlowToStart = players[1].view.mpvProperty("current-ao") == "avfoundation"
        players[1].view.seek(absolute: 0)
        try await Task.sleep(nanoseconds: isSlowToStart ? 6_000_000_000 : 2_500_000_000)
        let afterJump = await gap()
        XCTAssertLessThan(afterJump, 0.3)

        // Jump: everyone is ready again, there. Then a pause, everyone at the same picture.
        tell(command(.seek, at: 20))
        await waitUntil(10) { self.posts("Ready").count == 4 }
        XCTAssertEqual(posts("Ready").count, 4)
        tell(command(.play, at: 20, in: 0.1))
        try await Task.sleep(nanoseconds: 700_000_000)
        tell(command(.pause, at: 20.5))
        await waitUntil { players.allSatisfy { $0.view.mpvProperty("pause") == "yes" } }
        try await Task.sleep(nanoseconds: 400_000_000)
        for person in people {
            let place = await person.place()
            XCTAssertEqual(place, 20.5, accuracy: 0.15)
        }
    }

    /// Someone who arrives when the film has already started, on a slower Mac.
    func testAPlayerThatIsLateGoesWhereTheOthersAre() async throws {
        let person = try await start(video: try await TestVideo.make(seconds: 40, sound: true))[0]
        let player = person.openPlayer(makeItem(id: "film", type: "Movie"))
        await join(person)
        let together = person.model.together
        together.receive(queue(["film"], seconds: 2))
        // Sent while the video is still opening: kept until it is ready.
        together.receive(command(.play, at: 2, in: -8))
        await waitUntil(20) { player.view.mpvProperty("pause") == "no" && player.controller.isVideoShown }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let place = await person.place()
        XCTAssertGreaterThan(place, 11)
        XCTAssertEqual(posts("Ready").count, 1)

        // An older command that arrives late changes nothing.
        together.receive(command(.pause, at: 3, emitted: serverNow(-60)))
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(player.view.mpvProperty("pause"), "no")
        together.leave()
        XCTAssertNil(player.controller.groupControls)
        XCTAssertNotNil(person.model.playback, "the player stays open")
    }

    // MARK: Controls

    /// Player that only notes what it is told.
    private final class FakeEngine: PlayerEngine {
        var calls: [String] = []
        var place = PlayerPlace(seconds: 0, date: Date(), isPaused: true, isBusy: false)
        weak var model: AppModel?
        func togglePause() { calls.append("toggle") }
        func pause() { calls.append("pause"); later { $0.set(paused: true) } }
        func play() { calls.append("play"); later { $0.set(paused: false) } }
        func seek(relative seconds: Double) { calls.append("relative") }
        func seek(absolute seconds: Double) {
            calls.append("seek \(seconds)")
            later { $0.place = PlayerPlace(seconds: seconds, date: Date(), isPaused: $0.place.isPaused, isBusy: $0.place.isBusy) }
        }
        private func set(paused: Bool) { place = PlayerPlace(seconds: place.seconds, date: Date(), isPaused: paused, isBusy: place.isBusy) }
        /// Like mpv, which does what it is told a moment later.
        private func later(_ change: @escaping (FakeEngine) -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { change(self) }
        }
        func setVolume(_ volume: Double) {}
        func toggleMute() {}
        func setSpeed(_ speed: Double) { calls.append("speed \(speed)") }
        func selectAudio(id: Int) {}
        func selectSubtitle(id: Int?) {}
        func setAspectRatio(_ ratio: String) {}
        func setPanScan(_ value: Double) {}
        func jumpToChapter(_ index: Int) { calls.append("chapter") }
        func setSubtitlePosition(_ percent: Double) {}
        func setRenderingSuspended(_ suspended: Bool) {}
        func setProperty(_ name: String, to value: String) {}
        func readPlace() async -> PlayerPlace? { place }
        var openedURL: String? { model?.playback?.url }
        var hostWindow: NSWindow? { nil }
    }

    private func openFake(_ person: Person) -> (PlayerController, FakeEngine) {
        let (controller, engine) = (PlayerController(), FakeEngine())
        engine.model = person.model
        controller.engine = engine
        controller.isVideoShown = true
        controller.duration = 600
        person.model.videoController = controller
        return (controller, engine)
    }

    func testWhatTheUserAsksGoesToTheGroup() async throws {
        let person = try await start()[0]
        let (model, together) = (person.model, person.model.together)
        let (controller, engine) = openFake(person)
        controller.togglePlayPause()
        XCTAssertEqual(engine.calls, ["toggle"], "alone")
        await join(person)
        XCTAssertNil(controller.groupControls)
        together.receive(queue(["film", "next"]))
        await waitUntil { !self.posts("Ready").isEmpty }
        XCTAssertNotNil(controller.groupControls)
        engine.calls = []
        controller.chapters = [ChapterItem(index: 0, title: "One", timeSeconds: 0), ChapterItem(index: 1, title: "Two", timeSeconds: 100)]

        controller.togglePlayPause()
        await waitUntil { self.posts("Unpause").count == 1 }
        together.receive(command(.play, at: 0))
        controller.togglePlayPause()
        await waitUntil { self.posts("Pause").count == 1 }
        controller.seek(absolute: 42)
        await waitUntil { self.posts("Seek").count == 1 }
        controller.skipForward()
        await waitUntil { self.posts("Seek").count == 2 }
        controller.jumpToChapter(1)
        await waitUntil { self.posts("Seek").count == 3 }
        controller.stepSpeed(faster: true)
        XCTAssertEqual(posts("Unpause").count, 1)
        XCTAssertEqual(posts("Pause").count, 1)
        XCTAssertEqual(posts("Seek"), [
            #"{"PositionTicks":420000000}"#, #"{"PositionTicks":520000000}"#, #"{"PositionTicks":1000000000}"#
        ])
        XCTAssertFalse(engine.calls.contains { $0.hasPrefix("seek") || ["toggle", "relative", "chapter"].contains($0) }, "\(engine.calls)")
        XCTAssertEqual(controller.playbackSpeed, 1)

        // The end of the video, and another one chosen in the library.
        await waitUntil { model.upNext != nil }
        XCTAssertEqual(model.upNext?.id, "next")
        model.playbackFinished()
        await waitUntil { self.posts("NextItem").count == 1 }
        XCTAssertEqual(posts("NextItem"), [#"{"PlaylistItemId":"entry-film"}"#])
        model.play(makeItem(id: "other", type: "Movie"), startSeconds: 12)
        await waitUntil { self.posts("SetNewQueue").count == 1 }
        XCTAssertTrue(posts("SetNewQueue")[0].contains(#""PlayingQueue":["other"]"#), posts("SetNewQueue")[0])
        XCTAssertTrue(posts("SetNewQueue")[0].contains(#""StartPositionTicks":120000000"#))
        XCTAssertEqual(model.playback?.movie.id, "film", "opened when the server says so")

        // Someone falls asleep: the others go on.
        model.sleepTimer.onEnd?(0.1)
        XCTAssertNil(together.group)
        XCTAssertNil(controller.groupControls)
    }

    func testClosingThePlayerDoesNotStopTheOthers() async throws {
        let person = try await start()[0]
        let (model, together) = (person.model, person.model.together)
        let (controller, _) = openFake(person)
        defer { withExtendedLifetime(controller) {} } // the model does not keep it
        await join(person)
        together.receive(queue(["film"]))
        await waitUntil { model.playback != nil }
        model.playback = nil
        XCTAssertFalse(together.isFollowing)
        XCTAssertNotNil(together.group)
        await waitUntil { self.posts("SetIgnoreWait").count == 1 }
        XCTAssertEqual(posts("SetIgnoreWait"), [#"{"IgnoreWait":true}"#])
        together.receive(command(.play, at: 0))
        XCTAssertNil(model.playback)

        // The next video of the group opens again here.
        together.receive(queue(["second"]))
        await waitUntil { model.playback?.movie.id == "second" }
        XCTAssertEqual(model.playback?.movie.id, "second")
        XCTAssertTrue(together.isFollowing)
        XCTAssertEqual(posts("SetIgnoreWait").last, #"{"IgnoreWait":false}"#)

        // The group stops: the player closes, and this Mac still follows.
        together.receive(command(.stop, "second", at: 0))
        XCTAssertNil(model.playback)
        XCTAssertTrue(together.isFollowing)
        XCTAssertNotNil(together.group)
        XCTAssertFalse(together.isActive)
    }

    func testASlowNetworkMakesTheOthersWait() async throws {
        let person = try await start()[0]
        let together = person.model.together
        together.patience = 1
        let (controller, engine) = openFake(person)
        defer { withExtendedLifetime(controller) {} } // the model does not keep it
        await join(person)
        together.receive(queue(["film"]))
        await waitUntil { self.posts("Ready").count == 1 }
        together.receive(command(.play, at: 0))
        await waitUntil { engine.calls.contains("play") }
        engine.place = PlayerPlace(seconds: 3, date: Date(), isPaused: false, isBusy: true)
        await waitUntil { self.posts("Buffering").count == 1 }
        XCTAssertEqual(posts("Buffering").count, 1)
        XCTAssertTrue(posts("Buffering").first?.contains(#""PositionTicks":30000000"#) == true)
        // Meanwhile, someone asks for a pause: everyone still waits for this player.
        together.receive(command(.pause, at: 3))
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(posts("Ready").count, 1, "not ready yet")
        engine.place = PlayerPlace(seconds: 3, date: Date(), isPaused: true, isBusy: false)
        await waitUntil { self.posts("Ready").count == 2 }
        XCTAssertEqual(posts("Ready").count, 2)
        XCTAssertTrue(posts("Ready").last?.contains(#""IsPlaying":false"#) == true, "the server then says to everyone when to start")
    }

    /// The video being watched is shared: it was playing, and mpv pauses a moment later. The server only tells a player
    /// that is ready *paused* when to start.
    func testReadyMeansPausedAtTheRightPlace() async throws {
        let person = try await start()[0]
        let (controller, engine) = openFake(person)
        defer { withExtendedLifetime(controller) {} }
        let together = person.model.together
        person.model.playback = Playback(
            movie: makeItem(id: "film", type: "Movie"), url: "http://localhost/v", httpHeader: "", startSeconds: 0, subtitles: []
        )
        await join(person)
        engine.place = PlayerPlace(seconds: 100.2, date: Date(), isPaused: false, isBusy: false)
        together.receive(queue(["film"], seconds: 100))
        await waitUntil { self.posts("Ready").count == 1 }
        XCTAssertTrue(posts("Ready").first?.contains(#""IsPlaying":false"#) == true, posts("Ready").first ?? "")

        // The next one opens while the group jumps: ready there, and only there.
        engine.place = PlayerPlace(seconds: 0, date: Date(), isPaused: true, isBusy: false)
        together.receive(queue(["second"]))
        together.receive(command(.seek, "second", at: 1200))
        await waitUntil { self.posts("Ready").count == 2 }
        XCTAssertTrue(posts("Ready").last?.contains(#""PositionTicks":12000000000"#) == true, posts("Ready").last ?? "")
        XCTAssertFalse(engine.calls.contains("play"))

        // At the end of the file, then back: mpv would pause again at once if it were told to play too early.
        engine.place = PlayerPlace(seconds: 1300, date: Date(), isPaused: true, isBusy: false, isAtEnd: true)
        engine.calls = []
        together.receive(command(.play, "second", at: 10, in: -1))
        await waitUntil { engine.calls.contains("play") }
        XCTAssertFalse(engine.place.isAtEnd)
        XCTAssertEqual(engine.calls.filter { $0 == "play" }.count, 1)
    }

    /// What Jellyfin says after the creation of a group by someone who is watching: "stop", then an empty queue. The video
    /// must stay open: it is the one to share.
    func testCreatingAGroupKeepsTheVideoOpen() async throws {
        let person = try await start()[0]
        let (model, together) = (person.model, person.model.together)
        let (controller, engine) = openFake(person)
        defer { withExtendedLifetime(controller) {} }
        let film = makeItem(id: "film", type: "Movie")
        model.playback = Playback(movie: film, url: "http://localhost/v", httpHeader: "", startSeconds: 0, subtitles: [])
        engine.place = PlayerPlace(seconds: 61, date: Date(), isPaused: false, isBusy: false)
        await together.create(name: "Friday", sharing: (movie: film, seconds: 61))
        XCTAssertTrue(together.isBusy, "until the group comes through the connection")
        XCTAssertEqual(posts("New"), [#"{"GroupName":"Friday"}"#])
        let connection = try XCTUnwrap(person.connections.last)
        let (none, now) = (String(repeating: "0", count: 32), "2026-12-31T05:00:00.0000000Z")
        for message in [
            #"{"MessageType":"SyncPlayGroupUpdate","Data":{"GroupId":"g","Type":"GroupJoined","Data":{"GroupId":"g","GroupName":"Friday","State":"Idle","#
                + #""Participants":["Me"],"LastUpdatedAt":"\#(now)"}}}"#,
            #"{"MessageType":"SyncPlayCommand","Data":{"GroupId":"g","PlaylistItemId":"\#(none)","When":"\#(now)","PositionTicks":0,"Command":"Stop","#
                + #""EmittedAt":"\#(now)"}}"#,
            #"{"MessageType":"SyncPlayGroupUpdate","Data":{"GroupId":"g","Type":"PlayQueue","Data":{"Reason":"NewPlaylist","LastUpdate":"\#(now)","#
                + #""Playlist":[],"PlayingItemIndex":-1,"StartPositionTicks":610000000,"IsPlaying":false,"ShuffleMode":"Sorted","RepeatMode":"RepeatNone"}}}"#
        ] { connection.say(message) }
        await waitUntil { self.posts("SetNewQueue").count == 1 }
        XCTAssertEqual(posts("SetNewQueue").count, 1)
        XCTAssertTrue(posts("SetNewQueue").first?.contains(#""StartPositionTicks":610000000"#) == true)
        XCTAssertEqual(model.playback?.movie.id, "film")
        XCTAssertFalse(together.isActive)
        XCTAssertFalse(together.isBusy)
        XCTAssertNil(controller.groupControls)

        // The queue comes back: the same player, paused at the place of the group.
        together.receive(queue(["film"], seconds: 61))
        await waitUntil { self.posts("Ready").count == 1 }
        XCTAssertEqual(posts("Ready").count, 1)
        XCTAssertEqual(model.playback?.url, "http://localhost/v", "not opened again")
        XCTAssertTrue(together.isActive)

        // Stopped for everyone: now it does close.
        together.receive(command(.stop, at: 0))
        XCTAssertNil(model.playback)
    }

    func testTheTimerAtTheEndOfTheVideoLeavesTheGroup() async throws {
        let person = try await start()[0]
        let (controller, _) = openFake(person)
        defer { withExtendedLifetime(controller) {} }
        await join(person)
        person.model.together.receive(queue(["film", "next"]))
        await waitUntil { person.model.playback != nil }
        XCTAssertTrue(person.model.isPlayingVideoQueue, "buttons and card of the next video")
        person.model.sleepTimer.start(.end)
        person.model.playbackFinished()
        XCTAssertNil(person.model.together.group)
        XCTAssertFalse(person.model.isPlayingVideoQueue)
        await waitUntil { self.posts("Leave").count == 1 }
        XCTAssertEqual(posts("NextItem").count, 0, "the others are not taken along")
    }

    /// The connection drops for a moment after the player was closed: the server says everything again.
    func testANewConnectionDoesNotOpenAClosedPlayer() async throws {
        let person = try await start()[0]
        let (controller, _) = openFake(person)
        defer { withExtendedLifetime(controller) {} }
        let (model, together) = (person.model, person.model.together)
        await join(person)
        together.receive(queue(["film"]))
        await waitUntil { model.playback != nil }
        model.playback = nil
        person.connections[0].drop()
        await waitUntil { self.posts("Join").count == 2 }
        together.receive(queue(["film"]))
        await waitUntil { self.posts("SetIgnoreWait").count == 2 }
        XCTAssertNil(model.playback)
        XCTAssertFalse(together.isFollowing)
        XCTAssertEqual(posts("SetIgnoreWait").last, #"{"IgnoreWait":true}"#)

        await together.followAgain()
        XCTAssertTrue(together.isFollowing)
        together.receive(queue(["film"]))
        await waitUntil { model.playback != nil }
        XCTAssertEqual(model.playback?.movie.id, "film")
    }

    /// A proxy that lets the requests through, but not the web socket.
    func testAGroupIsNotJoinedWithoutItsConnection() async throws {
        let person = try await start()[0]
        let together = person.model.together
        together.makeConnection = { _ in
            let connection = FakeConnection()
            connection.drop()
            return connection
        }
        await together.join(SyncGroup(id: "g", name: "Friday", participants: []))
        XCTAssertNil(together.group)
        XCTAssertFalse(together.isBusy)
        XCTAssertNotNil(together.problem)
        XCTAssertEqual(posts("Join").count, 0)
        await together.refreshGroups()
        XCTAssertNotNil(together.problem, "still there to be read once the list is")

        // The same, without even an end.
        together.connectionLimit = 0.2
        together.makeConnection = { _ in FakeConnection() }
        await together.create(name: "Friday")
        XCTAssertFalse(together.isBusy)
        XCTAssertNotNil(together.problem)
        XCTAssertEqual(posts("New").count, 0)
        XCTAssertEqual(posts("Leave").count, 0, "no group was entered")
    }

    /// The connection drops just after the group was asked for: this account must not stay in it on the server.
    func testAGroupThatNeverCameIsLeft() async throws {
        let person = try await start()[0]
        let together = person.model.together
        await together.join(SyncGroup(id: "g", name: "Friday", participants: []))
        XCTAssertTrue(together.isBusy)
        XCTAssertEqual(posts("Join").count, 1)
        person.connections[0].drop()
        await waitUntil { self.posts("Leave").count == 1 }
        XCTAssertEqual(posts("Leave").count, 1)
        XCTAssertFalse(together.isBusy)
        XCTAssertNotNil(together.problem)

        // Put out of a group by the server: nothing to say to it.
        await join(person)
        together.receive(.left)
        XCTAssertNil(together.group)
        await join(person)
        await join(person)
        await waitUntil { self.posts("Join").count == 4 }
        XCTAssertEqual(posts("Leave").count, 2, "only the group that was left for another one")
    }

    /// Given up while the server is still busy with it, then another group: everything in order, or the server would keep
    /// this account in the wrong one.
    func testEnteringAndLeavingAreDoneInOrder() async throws {
        let person = try await start()[0]
        let together = person.model.together
        let gate = AsyncLatch()
        joinGate.withLock { $0 = gate }
        let first = Task { await together.join(SyncGroup(id: "g", name: "Friday", participants: [])) }
        try await gate.waitForRequest()
        person.connections[0].drop()
        await waitUntil { !together.isBusy }
        let second = Task { await together.create(name: "Saturday") }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(posts("Leave").count, 0, "not before the server has answered")
        gate.unblock()
        await first.value
        await second.value
        let actions = log.withLock { $0.map(\.line).filter { $0.contains("/Join") || $0.contains("/Leave") || $0.contains("/New") } }
        XCTAssertEqual(actions, ["POST /SyncPlay/Join", "POST /SyncPlay/Leave", "POST /SyncPlay/New"])
        XCTAssertTrue(together.isBusy, "waiting for the second group")
    }

    /// The end of the session closes the connection, and is also the answer to the request.
    func testAnExpiredSessionIsSeenEvenIfTheConnectionEndsFirst() async throws {
        let gate = AsyncLatch()
        let (model, _) = try await connectedModel { line in
            guard line.contains("/SyncPlay/Join") else { return nil }
            gate.requestReceived()
            return (401, "")
        }
        let connection = FakeConnection()
        connection.say("hello")
        model.together.makeConnection = { _ in connection }
        let joining = Task { await model.together.join(SyncGroup(id: "g", name: "Friday", participants: [])) }
        try await gate.waitForRequest()
        connection.drop()
        await waitUntil { !model.together.isBusy }
        XCTAssertNotNil(model.client)
        gate.unblock()
        await joining.value
        XCTAssertNil(model.client, "back to the sign-in screen")
    }

    /// A new connection that stays silent is given up for another one.
    func testASilentConnectionIsReplaced() async throws {
        let person = try await start()[0]
        let together = person.model.together
        await join(person)
        together.connectionLimit = 0.2
        let speaks = together.makeConnection
        var silent: [FakeConnection] = []
        together.makeConnection = { client in
            guard silent.isEmpty else { return try speaks(client) }
            silent.append(FakeConnection())
            return silent[0]
        }
        person.connections[0].drop()
        await waitUntil { person.connections.count == 2 && self.posts("Join").count == 2 }
        XCTAssertEqual(silent.map(\.isClosed), [true])
        XCTAssertEqual(posts("Join").count, 2, "not asked while nobody was listening")
        XCTAssertNotNil(together.group)
    }

    /// Nothing opens here after a refusal: the others must not wait for this player.
    func testARefusalDoesNotHoldBackTheOthers() async throws {
        let person = try await start()[0]
        let (controller, _) = openFake(person)
        defer { withExtendedLifetime(controller) {} }
        let (model, together) = (person.model, person.model.together)
        await join(person)
        together.receive(queue(["film"]))
        await waitUntil { model.playback != nil }
        model.playback = nil
        await waitUntil { self.posts("SetIgnoreWait").count == 1 }

        refused.withLock { $0 = ["POST /SyncPlay/Join", "POST /SyncPlay/SetNewQueue"] }
        await together.followAgain()
        XCTAssertFalse(together.isFollowing)
        await waitUntil { self.posts("SetIgnoreWait").count == 3 }
        XCTAssertEqual(posts("SetIgnoreWait").last, #"{"IgnoreWait":true}"#)
        together.play(makeItem(id: "other", type: "Movie"), at: 0)
        await waitUntil { self.posts("SetIgnoreWait").count == 5 }
        XCTAssertEqual(posts("SetIgnoreWait").suffix(2), [#"{"IgnoreWait":false}"#, #"{"IgnoreWait":true}"#])
        XCTAssertNil(model.playback)
    }

    func testAnExpiredSessionIsNotIgnored() async throws {
        for isClosed in [false, true] {
            let (model, _) = try await connectedModel { $0.contains("/SyncPlay/") ? (401, "") : nil }
            let refresh = Task { await model.together.refreshGroups() }
            if isClosed { refresh.cancel() } // the window that lists the groups
            await refresh.value
            XCTAssertNil(model.client, "back to the sign-in screen")
        }
    }

    // MARK: Web socket

    func testTheSocketSignsInWithoutTheTokenInItsAddress() async throws {
        let parameters = NWParameters.tcp
        let options = NWProtocolWebSocket.Options()
        let asked = OSAllocatedUnfairLock<[String: String]>(initialState: [:])
        options.setClientRequestHandler(.global()) { _, headers in
            asked.withLock { seen in for header in headers { seen[header.name.lowercased()] = header.value } }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        let listener = try NWListener(using: parameters, on: .any)
        let received = OSAllocatedUnfairLock<[String]>(initialState: [])
        let accepted = OSAllocatedUnfairLock<NWConnection?>(initialState: nil)
        listener.newConnectionHandler = { connection in
            accepted.withLock { $0 = connection }
            connection.start(queue: .global())
            let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            connection.send(content: Data("hello".utf8), contentContext: context, completion: .idempotent)
            connection.receiveMessage { data, _, _, _ in
                if let data { received.withLock { $0.append(String(bytes: data, encoding: .utf8) ?? "") } }
            }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        await waitUntil { listener.port?.rawValue ?? 0 != 0 }
        let port = try XCTUnwrap(listener.port?.rawValue)
        let dir = FileManager.default.temporaryDirectory.path
        let session = SessionInfo(serverUrl: "http://127.0.0.1:\(port)", serverId: "s", userId: "u", accessToken: "secret-token")
        let request = try JellyfinClient.restore(info: session, cacheDir: dir).socketRequest()
        XCTAssertFalse(request.url.contains("secret-token"))

        let socket = try SyncSocket(request)
        var messages = socket.messages.makeAsyncIterator()
        let first = await messages.next()
        XCTAssertEqual(first, "hello")
        XCTAssertTrue(asked.withLock { $0["authorization"]?.contains("secret-token") == true })
        socket.send("answer")
        await waitUntil { received.withLock { $0 } == ["answer"] }
        XCTAssertEqual(received.withLock { $0 }, ["answer"])
        accepted.withLock { $0?.cancel() }
        let end = await messages.next()
        XCTAssertNil(end, "the end of the connection is told")
        socket.close()
    }
}
