import Foundation
import Observation
import os

/// Watching the same video at the same time as other people ("SyncPlay" in Jellyfin).
///
/// The server decides: play, pause and jumps are asked of it, and it answers to everyone with a command and the time to
/// carry it out. This class carries them out on the player of the app, tells the server when the player is ready, and keeps
/// it at the same place as the others.
@MainActor
@Observable
final class WatchTogether {
    /// What the group is doing, as of the last command.
    enum Playing: Equatable {
        case nothing
        case paused(at: Double)
        /// Position at a time of the server (milliseconds).
        case running(from: Double, since: Double)
    }

    private(set) var groups: [SyncGroup] = []
    private(set) var group: SyncGroup?
    /// Someone is not ready: everyone waits.
    private(set) var isWaiting = false
    /// Joining a group.
    private(set) var isBusy = false
    /// Why the last thing asked for did not work, and why the groups could not be listed.
    private(set) var problem: String?
    private(set) var listProblem: String?
    /// False once the player was closed by the user: the group goes on without this Mac until its next video.
    private(set) var isFollowing = true
    private(set) var hasNext = false
    private(set) var hasPrevious = false
    /// The group has a video open (or opening).
    private(set) var hasVideo = false

    /// The player obeys the group.
    var isActive: Bool { group != nil && isFollowing && hasVideo }

    @ObservationIgnored weak var model: AppModel?
    /// Replaced in the tests.
    @ObservationIgnored var makeConnection: (JellyfinClient) throws -> SyncConnection = { try SyncSocket($0.socketRequest()) }
    @ObservationIgnored var reconnectionDelays: [Double] = [1, 2, 4, 8, 15, 30]
    /// Seconds given to a connection to say its first word.
    @ObservationIgnored var connectionLimit = 10.0
    /// The player waits for the network for this long before the others are asked to wait.
    @ObservationIgnored var patience = 2

    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private var connection: SyncConnection?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var hasSpoken = false
    /// The server was asked to put this account in a group, and not to take it out yet.
    @ObservationIgnored private var mustLeave = false
    /// The last request to enter or leave a group (see `inTurn`).
    @ObservationIgnored private var lastMove: Task<Void, Error>?
    @ObservationIgnored private var clock = ClockSample(offsetMs: 0, roundTripMs: 0)
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var keepAliveTask: Task<Void, Never>?
    /// Changes each time a group is joined or left: what was started for the former one stops there.
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var playTask: Task<Void, Never>?
    /// Waits for the network, while the others wait for this player.
    @ObservationIgnored private var stallTask: Task<Void, Never>?
    /// Opens the item of the group and waits until it can start.
    @ObservationIgnored private var openTask: Task<Void, Never>?
    /// Carries out the last command, then keeps the player in place.
    @ObservationIgnored private var commandTask: Task<Void, Never>?

    @ObservationIgnored private var queue: [SyncQueueItem] = [] { didSet { updateNeighbours() } }
    @ObservationIgnored private var index = 0 { didSet { updateNeighbours() } }
    @ObservationIgnored private var queueDate: Int64 = 0
    @ObservationIgnored private var commandDate: Int64 = 0
    @ObservationIgnored private var playing = Playing.nothing
    /// Item of the queue that the player has open and ready. Until then, the last command waits.
    @ObservationIgnored private var readyEntry: String?
    @ObservationIgnored private var pending: Command?

    private struct Command {
        let kind: SyncCommandKind
        let position: Double
        /// Times of the server (milliseconds): when to do it, and when it was sent.
        let when: Double
        let date: Int64
    }
    /// Video to play for everyone once the group is joined.
    @ObservationIgnored private var toShare: (movie: Movie, seconds: Double)?
    private let logger = Logger(subsystem: "com.playfin.app", category: "Together")

    private var entry: String? { queue.indices.contains(index) ? queue[index].entryId : nil }
    private var engine: PlayerEngine? { model?.videoController?.engine }
    /// Time of the server, in milliseconds.
    private func serverTime(_ date: Date = Date()) -> Double { date.timeIntervalSince1970 * 1000 + clock.offsetMs }

    // MARK: Groups

    func refreshGroups() async {
        guard let client = model?.client else { return }
        do {
            let found = try await client.syncGroups()
            guard model?.client === client else { return }
            groups = found
            listProblem = nil
        } catch {
            guard model?.client === client else { return }
            signOutIfExpired(error, client) // even once the window is closed
            guard !Task.isCancelled, model?.client === client else { return }
            groups = []
            listProblem = Self.message(for: error)
        }
    }

    /// `sharing`: the video being watched, that everyone then opens.
    func create(name: String, sharing: (movie: Movie, seconds: Double)? = nil) async {
        await enter(sharing: sharing) { try await $0.syncCreateGroup(name: name) }
    }

    func join(_ group: SyncGroup) async {
        await enter(sharing: nil) { try await $0.syncJoinGroup(groupId: group.id) }
    }

    /// The player was closed: opens again what the group is watching.
    func followAgain() async {
        guard let group, let client, !isFollowing else { return }
        let round = round
        do {
            try await client.syncIgnoreWait(ignore: false)
            guard round == self.round else { return }
            isFollowing = true
            readyEntry = nil
            forgetDates()
            problem = nil
            try await inTurn { try await client.syncJoinGroup(groupId: group.id) }.value
        } catch {
            signOutIfExpired(error, client)
            guard round == self.round else { return }
            isFollowing = false
            problem = Self.message(for: error)
            doNotWaitForMe()
        }
    }

    private func enter(sharing: (movie: Movie, seconds: Double)?, _ request: @escaping (JellyfinClient) async throws -> Void) async {
        guard !isBusy, let client = model?.client else { return }
        end(because: nil)
        let round = round
        isBusy = true
        toShare = sharing
        // The former group first (see `end`).
        _ = await lastMove?.result
        guard round == self.round else { return }
        do {
            try await connect(client, round: round)
            guard round == self.round else { return }
            mustLeave = true
            try await inTurn { try await request(client) }.value
        } catch {
            signOutIfExpired(error, client)
            guard round == self.round else { return }
            end(because: Self.message(for: error))
            return
        }
        // The group itself comes through the connection. Never: this account must not stay in it on the server.
        Task {
            try? await Task.sleep(for: .seconds(15))
            guard round == self.round, group == nil else { return }
            end(because: tr("The server could not be reached."))
        }
    }

    /// The user leaves the group: their player stays open, and is theirs again.
    func leave() {
        guard group != nil else { return }
        end(because: nil)
    }

    /// Another profile is opened.
    func reset() {
        end(because: nil)
        groups = []
        (problem, listProblem) = (nil, nil)
    }

    /// Entering and leaving, one after the other: sent together, the server could do them in the wrong order, and keep this
    /// account in a group that was given up.
    private func inTurn(_ body: @escaping () async throws -> Void) -> Task<Void, Error> {
        let former = lastMove
        let move = Task {
            _ = await former?.result
            try await body()
        }
        lastMove = move
        return move
    }

    /// Everything goes back as it was before the group. This account must not stay in it on the server: the others would
    /// wait for it.
    private func end(because reason: String?) {
        if mustLeave, let client { _ = inTurn { try await client.syncLeaveGroup() } }
        mustLeave = false
        let wasIn = group != nil
        round += 1
        for task in [listenTask, clockTask, keepAliveTask, playTask, stallTask, openTask, commandTask] { task?.cancel() }
        connection?.close()
        connection = nil
        client = nil
        group = nil
        isBusy = false
        isWaiting = false
        isFollowing = true
        failures = 0
        queue = []
        playing = .nothing
        readyEntry = nil
        pending = nil
        toShare = nil
        forgetDates()
        problem = reason
        updateControls()
        guard wasIn else { return }
        engine?.setSpeed(1)
        model?.groupEnded()
        if let reason { notify(reason, "person.2.slash") }
    }

    private func signOutIfExpired(_ error: Error, _ client: JellyfinClient) {
        if model?.isSessionExpired(error) == true { model?.fail(error, for: client) }
    }

    private func forgetDates() { (queueDate, commandDate) = (0, 0) }

    static func message(for error: Error) -> String {
        switch error as? JellyfinError {
        case .Forbidden: tr("The server does not allow this account to watch with others.")
        case .Network, .ServerUnreachable: tr("The server could not be reached.")
        case .NotFound: tr("This group no longer exists.")
        default: tr("The server refused it.")
        }
    }

    // MARK: Connection

    private func connect(_ client: JellyfinClient, round: Int) async throws {
        self.client = client
        listen(on: try makeConnection(client))
        // The clock first: a command says at what time of the server it is to be done.
        await readClock(client, count: 5)
        await waitForConnection()
        guard round == self.round else { return }
        guard hasSpoken else { throw JellyfinError.ServerUnreachable(message: "web socket") }
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                await self?.readClock(client, count: 4)
            }
        }
    }

    private func readClock(_ client: JellyfinClient, count: Int) async {
        var samples: [ClockSample] = []
        for _ in 0..<count {
            if let sample = try? await client.clockSample() { samples.append(sample) }
        }
        guard let best = bestClock(samples: samples), self.client === client else { return }
        clock = best
        guard group != nil else { return }
        try? await client.syncPing(oneWayMs: UInt32(min(max(best.roundTripMs / 2, 0), 10_000)))
    }

    /// The server speaks first. What it says to someone who is not listening yet is lost.
    private func waitForConnection() async {
        let (connection, limit) = (connection, Date().addingTimeInterval(connectionLimit))
        while !hasSpoken, connection === self.connection, Date() < limit { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func listen(on connection: SyncConnection) {
        hasSpoken = false
        keepAliveTask?.cancel()
        self.connection?.close()
        self.connection = connection
        listenTask?.cancel()
        listenTask = Task { [weak self] in
            for await text in connection.messages {
                guard !Task.isCancelled else { return }
                self?.failures = 0
                self?.hasSpoken = true
                if let message = parseSyncMessage(text: text) { self?.receive(message) }
            }
            guard !Task.isCancelled else { return }
            await self?.reconnect()
        }
    }

    /// The network dropped for a moment: the server still has this Mac in the group, and says again what it is doing.
    private func reconnect() async {
        guard let client else { return }
        // Closed before the group was joined: this server does not let such a connection through.
        guard let group else { end(because: tr("The server could not be reached.")); return }
        let round = round
        while reconnectionDelays.indices.contains(failures) {
            let delay = reconnectionDelays[failures]
            failures += 1
            try? await Task.sleep(for: .seconds(delay))
            guard round == self.round, !Task.isCancelled else { return }
            guard let connection = try? makeConnection(client) else { continue }
            logger.info("Connecting to the group again")
            forgetDates()
            Task {
                await waitForConnection()
                guard connection === self.connection else { return }
                // Its end starts the next attempt.
                guard hasSpoken else { connection.close(); return }
                do { try await inTurn { try await client.syncJoinGroup(groupId: group.id) }.value } catch {
                    signOutIfExpired(error, client)
                    guard round == self.round else { return }
                    if case JellyfinError.NotFound = error { end(because: Self.message(for: error)) }
                }
            }
            listen(on: connection) // ends the task that called this
            return
        }
        end(because: tr("The connection to the group was lost."))
    }

    private func keepAlive(every seconds: UInt32) {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.connection?.send(#"{"MessageType":"KeepAlive"}"#)
                try? await Task.sleep(for: .seconds(max(Double(seconds) / 2, 1)))
            }
        }
    }

    // MARK: Messages

    /// Not private: the tests give messages without a server.
    func receive(_ message: SyncMessage) {
        switch message {
        case .joined(let joined):
            let isNew = group?.id != joined.id
            group = joined
            isBusy = false
            updateControls()
            if isNew { notify(tr("Watching together: \(joined.name)"), "person.2.fill") }
            if let toShare {
                self.toShare = nil
                play(toShare.movie, at: toShare.seconds)
            }
            if let client { Task { try? await client.syncPing(oneWayMs: UInt32(min(max(clock.roundTripMs / 2, 0), 10_000))) } }
        case .left:
            guard group != nil else { return }
            mustLeave = false
            end(because: tr("You are no longer in the group."))
        case .personJoined(let name):
            group?.participants.append(name)
            notify(tr("\(name) has joined the group"), "person.fill.badge.plus")
        case .personLeft(let name):
            if let place = group?.participants.firstIndex(of: name) { group?.participants.remove(at: place) }
            notify(tr("\(name) has left the group"), "person.fill.badge.minus")
        case .queue(let items, let index, let startTicks, let isNew, let updatedMs):
            guard updatedMs >= queueDate else { return }
            queueDate = updatedMs
            let former = entry
            queue = items
            self.index = Int(index)
            guard let entry else {
                // Empty from the start (see `.stop`), or emptied by someone.
                if former != nil { stopPlayer() }
                return
            }
            model?.showGroupNeighbours()
            if entry != former || (isNew && isFollowing) {
                open(entry, at: Double(startTicks) / ticksPerSecond)
            } else if isNew {
                // Said again after a lost connection, to someone who has closed this video.
                doNotWaitForMe()
            }
        case .command(let kind, let entryId, let positionTicks, let whenMs, let emittedMs):
            // Two of them can cross on the way: the last one sent counts.
            guard emittedMs >= commandDate, entryId == entry || kind == .stop else { return }
            commandDate = emittedMs
            let position = Double(positionTicks) / ticksPerSecond
            switch kind {
            case .play: playing = .running(from: position, since: Double(whenMs))
            case .pause, .seek: playing = .paused(at: position)
            case .stop:
                // Also what the server says to someone who joins a group that watches nothing: what they were watching on
                // their own, perhaps to share it, goes on.
                if entry != nil { stopPlayer() }
                return
            }
            let command = Command(kind: kind, position: position, when: Double(whenMs), date: emittedMs)
            // Not open yet: the last command is carried out as soon as it is.
            if readyEntry == entry { carryOut(command) } else { pending = command }
        case .waiting(let isWaiting):
            self.isWaiting = isWaiting
        case .refused(let reason):
            end(because: reason == .noAccess ? tr("Your account may not see what this group is watching.") : tr("This group no longer exists."))
        case .keepAlive(let seconds):
            keepAlive(every: seconds)
        }
    }

    private func notify(_ text: String, _ systemImage: String) {
        model?.videoController?.show(PlayerNotice(text: text, systemImage: systemImage))
    }

    // MARK: What the user asks for

    /// Buttons, keys and media keys of the player go through here (see `PlayerController.groupControls`).
    private func updateControls() {
        guard let controller = model?.videoController else { return }
        controller.groupControls = isActive ? GroupControls(
            playPause: { [weak self] in self?.playPause() },
            seek: { [weak self] seconds in self?.request { try await $0.syncSeek(positionTicks: ticks(seconds)) } }
        ) : nil
    }

    /// A player was opened.
    func playerOpened() { updateControls() }

    private func playPause() {
        // While someone is not ready, "play" starts without them.
        if case .running = playing { request { try await $0.syncPause() } } else { request { try await $0.syncPlay() } }
    }

    /// Everyone goes to the next video of the queue. Several players asking at the same time only move once.
    func changeItem(forward: Bool) {
        guard isActive, let entry, forward ? hasNext : hasPrevious else { return }
        request { try await $0.syncChangeItem(entryId: entry, forward: forward) }
    }

    /// Everyone opens this video. An episode comes with those that follow it.
    func play(_ movie: Movie, at seconds: Double) {
        guard group != nil, let client else { return }
        let round = round
        // Another choice made meanwhile replaces this one.
        playTask?.cancel()
        playTask = Task {
            var ids = [movie.id]
            if movie.itemType == "Episode", let seriesId = movie.seriesId, let episodes = try? await client.seriesEpisodes(seriesId: seriesId),
               let place = episodes.firstIndex(where: { $0.id == movie.id }) {
                ids = episodes[place...].prefix(50).map(\.id)
            }
            guard round == self.round, !Task.isCancelled else { return }
            if !isFollowing { await ask { try await $0.syncIgnoreWait(ignore: false) } }
            guard round == self.round, !Task.isCancelled else { return }
            let isDone = await ask { try await $0.syncSetQueue(itemIds: ids, index: 0, startTicks: ticks(seconds)) }
            if !isDone, round == self.round, !isFollowing { doNotWaitForMe() }
        }
    }

    /// The user closed the player: the others go on, and no longer wait for this one.
    func playerClosed() {
        guard isActive else { return }
        stopFollowing()
    }

    private func stopFollowing(because reason: String? = nil) {
        isFollowing = false
        readyEntry = nil
        pending = nil
        for task in [stallTask, openTask, commandTask] { task?.cancel() }
        engine?.setSpeed(1)
        updateControls()
        if let reason { complain(reason) }
        doNotWaitForMe()
    }

    /// Nothing of the group is open here: the others go on without this player.
    private func doNotWaitForMe() { request { try await $0.syncIgnoreWait(ignore: true) } }

    private func request(_ body: @escaping @Sendable (JellyfinClient) async throws -> Void) {
        Task { await ask(body) }
    }

    /// False when the server did not do it.
    @discardableResult
    private func ask(_ body: (JellyfinClient) async throws -> Void) async -> Bool {
        guard let client else { return false }
        let round = round
        do {
            try await body(client)
            return true
        } catch {
            signOutIfExpired(error, client)
            guard round == self.round, group != nil else { return false }
            complain(Self.message(for: error))
            return false
        }
    }

    /// In the player if it is open, otherwise in the window of the groups.
    private func complain(_ text: String) {
        if model?.playback != nil, model?.videoController != nil { notify(text, "exclamationmark.triangle") } else { problem = text }
    }

    // MARK: Opening an item

    private func updateNeighbours() {
        hasVideo = entry != nil
        hasNext = queue.indices.contains(index + 1)
        hasPrevious = queue.indices.contains(index - 1)
        updateControls()
    }

    /// Item of the queue next to the current one.
    func neighbour(forward: Bool) async -> Movie? {
        let place = forward ? index + 1 : index - 1
        guard queue.indices.contains(place), let client else { return nil }
        return try? await client.itemDetails(itemId: queue[place].itemId)
    }

    private func stopPlayer() {
        playing = .nothing
        readyEntry = nil
        pending = nil
        for task in [stallTask, openTask, commandTask] { task?.cancel() }
        // Not a choice of this user: they follow the group for its next video.
        queue = []
        if isFollowing, model?.playback != nil { model?.playback = nil }
    }

    private func open(_ entry: String, at seconds: Double) {
        guard let client, let item = queue.first(where: { $0.entryId == entry }) else { return }
        playing = .paused(at: seconds)
        readyEntry = nil
        pending = nil
        for task in [stallTask, openTask, commandTask] { task?.cancel() }
        engine?.setSpeed(1)
        problem = nil
        openTask = Task {
            if !isFollowing {
                isFollowing = true
                updateControls()
                await ask { try await $0.syncIgnoreWait(ignore: false) }
            }
            let movie = try? await client.itemDetails(itemId: item.itemId)
            guard !Task.isCancelled, self.entry == entry else { return }
            guard let movie, !movie.isAudio else {
                stopFollowing(because: movie == nil
                    ? tr("This video could not be opened.") : tr("The group is listening to music: Playfin only follows videos."))
                return
            }
            if model?.playback?.movie.id == movie.id, engine != nil {
                engine?.pause()
                engine?.seek(absolute: seconds)
            } else {
                model?.openForGroup(movie, at: seconds)
            }
            await getReady(entry, at: seconds)
        }
    }

    /// Tells the server once the item is on screen, then carries out what was asked meanwhile.
    private func getReady(_ entry: String, at seconds: Double) async {
        var target = seconds
        while true {
            let place = await placeOnceReady(near: target, limit: 90)
            guard !Task.isCancelled, self.entry == entry else { return }
            guard let place else {
                stopFollowing(because: tr("This video could not be opened."))
                return
            }
            // The group went elsewhere while the video was opening.
            if let pending, pending.kind != .play, abs(pending.position - target) > 0.3 {
                target = pending.position
                self.pending = nil
                engine?.seek(absolute: target)
                continue
            }
            let early = pending
            pending = nil
            readyEntry = entry
            await report(place, isReady: true)
            // Unless a more recent one has already been carried out.
            guard !Task.isCancelled, self.entry == entry, let early, early.kind == .play, early.date == commandDate else { return }
            carryOut(early)
            return
        }
    }

    /// Waits until the player shows its picture at this position, without waiting for the network. A stream that cannot
    /// start exactly there is given as it is after a while: the server then says where to go.
    private func placeOnceReady(near seconds: Double, limit: Double) async -> PlayerPlace? {
        let deadline = Date().addingTimeInterval(limit)
        var settledSince: Date?
        while !Task.isCancelled, Date() < deadline {
            // Paused: the order is on its way to the player. Said to be playing, the server would not tell it when to start.
            if let place = await placeIfShown(), !place.isBusy, place.isPaused {
                if abs(place.seconds - seconds) < 0.45 || (place.isAtEnd && seconds > place.seconds) { return place }
                if let settledSince, Date().timeIntervalSince(settledSince) > 3 { return place }
                settledSince = settledSince ?? Date()
            } else {
                settledSince = nil
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        return nil
    }

    /// Nil while the item, or another quality of it, is opening.
    private func placeIfShown() async -> PlayerPlace? {
        guard let engine, model?.videoController?.isVideoShown == true, engine.openedURL == model?.playback?.url else { return nil }
        return await engine.readPlace()
    }

    private func report(_ place: PlayerPlace, isReady: Bool) async {
        guard let entry else { return }
        let state = SyncPlayerState(
            entryId: entry, positionTicks: ticks(place.seconds), isPlaying: !place.isPaused, whenMs: Int64(serverTime(place.date))
        )
        await ask { try await $0.syncReport(state: state, isReady: isReady) }
    }

    // MARK: Carrying out the commands

    private func carryOut(_ command: Command) {
        guard isFollowing else { return }
        commandTask?.cancel()
        // A pause does not change that the others are waiting for this player.
        if command.kind != .pause { stallTask?.cancel() }
        engine?.setSpeed(1)
        commandTask = Task {
            switch command.kind {
            case .play: await start(from: command.position, at: command.when)
            case .pause:
                await wait(until: command.when)
                guard !Task.isCancelled, let engine else { return }
                engine.pause()
                if let place = await engine.readPlace(), !Task.isCancelled, abs(place.seconds - command.position) > 0.2 {
                    engine.seek(absolute: command.position)
                }
            case .seek:
                engine?.pause()
                engine?.seek(absolute: command.position)
                if let place = await placeOnceReady(near: command.position, limit: 60), !Task.isCancelled { await report(place, isReady: true) }
            case .stop: break
            }
        }
    }

    private func wait(until when: Double) async {
        let left = when - serverTime()
        if left > 0 { try? await Task.sleep(for: .milliseconds(min(left, 30_000))) }
    }

    /// Everyone starts at the same instant. Too late for that: this player goes where the others already are.
    private func start(from position: Double, at when: Double) async {
        var known: PlayerPlace?
        while !Task.isCancelled, known == nil {
            known = await placeIfShown()
            if known == nil { try? await Task.sleep(for: .milliseconds(100)) }
        }
        guard let place = known, !Task.isCancelled else { return }
        if when > serverTime() {
            if abs(place.seconds - position) > 0.1 { engine?.seek(absolute: position) }
            await wait(until: when)
        } else if place.isPaused || place.isAtEnd {
            let expected = position + (serverTime() - when) / 1000
            // A short delay is made up for by the speed.
            if abs(place.seconds - expected) > 1 { engine?.seek(absolute: expected) }
        }
        // Still at the end of the file, mpv would pause again at once (see `MPVNSView.replay`).
        if place.isAtEnd {
            for _ in 0..<60 where !Task.isCancelled {
                guard await placeIfShown()?.isAtEnd != false else { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard !Task.isCancelled else { return }
        engine?.play()
        await keepUp(from: position, since: when)
    }

    /// Once a second: a player a little late or early plays a little faster or slower, and nobody notices.
    private func keepUp(from position: Double, since: Double) async {
        var isCorrecting = false
        var stalls = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let engine, let place = await placeIfShown(), !Task.isCancelled else { continue }
            guard !place.isAtEnd else {
                if isCorrecting { engine.setSpeed(1) }
                return
            }
            if place.isBusy {
                stalls += 1
                if stalls >= patience { askToWait(at: place); return }
                continue
            }
            stalls = 0
            let expected = position + (serverTime(place.date) - since) / 1000
            // The others are at the end: nothing left to catch up with.
            if let duration = model?.videoController?.duration, duration > 0, expected > duration - 1 {
                if isCorrecting { engine.setSpeed(1) }
                isCorrecting = false
                continue
            }
            switch syncCorrection(position: place.seconds, expected: expected, isCorrecting: isCorrecting) {
            case .none:
                if isCorrecting { engine.setSpeed(1) }
                isCorrecting = false
            case .speed(let rate):
                engine.setSpeed(rate)
                isCorrecting = true
            case .jump(let seconds):
                engine.setSpeed(1)
                isCorrecting = false
                engine.seek(absolute: seconds)
            }
        }
    }

    /// The network is too slow here: the others wait. Once ready, the server says where to start again.
    /// Apart from the commands: one of them (a pause asked by someone) must not leave everyone waiting for this player.
    private func askToWait(at place: PlayerPlace) {
        playing = .paused(at: place.seconds)
        engine?.pause()
        engine?.setSpeed(1)
        stallTask?.cancel()
        stallTask = Task {
            await report(place, isReady: false)
            while !Task.isCancelled {
                if let place = await placeIfShown(), !place.isBusy, place.isPaused {
                    if !Task.isCancelled { await report(place, isReady: true) }
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}

/// Where the player is, at a precise time.
struct PlayerPlace: Sendable, Equatable {
    let seconds: Double
    let date: Date
    let isPaused: Bool
    /// Jumping, or waiting for the network.
    let isBusy: Bool
    var isAtEnd = false
}

/// Watching together: play, pause and jumps are asked of the group, which then tells every player.
struct GroupControls {
    let playPause: () -> Void
    let seek: (Double) -> Void
}
