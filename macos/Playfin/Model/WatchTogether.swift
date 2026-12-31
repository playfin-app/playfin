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
    private(set) var isBusy = false
    var problem: String?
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
    /// The player waits for the network for this long before the others are asked to wait.
    @ObservationIgnored var patience = 2

    @ObservationIgnored private var client: JellyfinClient?
    @ObservationIgnored private var connection: SyncConnection?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var hasSpoken = false
    @ObservationIgnored private var clock = ClockSample(offsetMs: 0, roundTripMs: 0)
    @ObservationIgnored private var listenTask: Task<Void, Never>?
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var keepAliveTask: Task<Void, Never>?
    /// Opens the item of the group and waits until it can start.
    @ObservationIgnored private var openTask: Task<Void, Never>?
    /// Carries out the last command, then keeps the player in place.
    @ObservationIgnored private var commandTask: Task<Void, Never>?

    @ObservationIgnored private var queue: [SyncQueueItem] = [] { didSet { updateNeighbours() } }
    @ObservationIgnored private var index = 0 { didSet { updateNeighbours() } }
    @ObservationIgnored private var queueDate: Int64 = 0
    @ObservationIgnored private var commandDate: Int64 = 0
    @ObservationIgnored private var playing = Playing.nothing
    /// Item of the queue that the player has open and ready. Commands wait until then.
    @ObservationIgnored private var readyEntry: String?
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
            problem = nil
        } catch {
            guard model?.client === client else { return }
            groups = []
            problem = Self.message(for: error)
        }
    }

    /// `sharing`: the video being watched, that everyone then opens.
    func create(name: String, sharing: (movie: Movie, seconds: Double)? = nil) async {
        toShare = sharing
        await enter { try await $0.syncCreateGroup(name: name) }
    }

    func join(_ group: SyncGroup) async {
        toShare = nil
        await enter { try await $0.syncJoinGroup(groupId: group.id) }
    }

    /// The player was closed: opens again what the group is watching.
    func followAgain() async {
        guard let group, let client, !isFollowing else { return }
        isFollowing = true
        readyEntry = nil
        forgetDates()
        await ask { try await client.syncIgnoreWait(ignore: false) }
        await ask { try await client.syncJoinGroup(groupId: group.id) }
    }

    private func enter(_ request: (JellyfinClient) async throws -> Void) async {
        guard !isBusy, let client = model?.client else { return }
        isBusy = true
        problem = nil
        defer { isBusy = false }
        if group != nil { leave() }
        do {
            try await connect(client)
            guard self.client === client else { return }
            try await request(client)
        } catch {
            guard self.client === client else { return }
            if model?.isSessionExpired(error) == true { model?.fail(error, for: client) }
            end(because: Self.message(for: error))
        }
    }

    /// The user leaves the group: their player stays open, and is theirs again.
    func leave() {
        guard let client, group != nil else { return }
        Task { try? await client.syncLeaveGroup() }
        end(because: nil)
    }

    /// Another profile is opened.
    func reset() {
        if group != nil { leave() } else { end(because: nil) }
        groups = []
        problem = nil
    }

    /// Everything goes back as it was before the group.
    private func end(because reason: String?) {
        let wasIn = group != nil
        for task in [listenTask, clockTask, keepAliveTask, openTask, commandTask] { task?.cancel() }
        connection?.close()
        connection = nil
        client = nil
        group = nil
        isWaiting = false
        isFollowing = true
        failures = 0
        queue = []
        playing = .nothing
        readyEntry = nil
        toShare = nil
        forgetDates()
        problem = reason
        if wasIn { engine?.setSpeed(1) }
        updateControls()
        if wasIn, let reason { notify(reason, "person.2.slash") }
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

    private func connect(_ client: JellyfinClient) async throws {
        self.client = client
        listen(on: try makeConnection(client))
        // The clock first: a command says at what time of the server it is to be done.
        await readClock(client, count: 5)
        await waitForConnection()
        clockTask?.cancel()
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
        for _ in 0..<60 where !hasSpoken && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func listen(on connection: SyncConnection) {
        hasSpoken = false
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
        guard let client, let group else { return }
        guard reconnectionDelays.indices.contains(failures) else {
            end(because: tr("The connection to the group was lost."))
            return
        }
        let delay = reconnectionDelays[failures]
        failures += 1
        try? await Task.sleep(for: .seconds(delay))
        guard !Task.isCancelled, self.client === client, let connection = try? makeConnection(client) else { return }
        logger.info("Connecting to the group again")
        forgetDates()
        listen(on: connection) // ends the task that called this
        Task {
            await waitForConnection()
            guard self.connection === connection else { return }
            try? await client.syncJoinGroup(groupId: group.id)
        }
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
            updateControls()
            if isNew { notify(tr("You are watching together: \(joined.name)"), "person.2.fill") }
            if let toShare {
                self.toShare = nil
                play(toShare.movie, at: toShare.seconds)
            }
            if let client { Task { try? await client.syncPing(oneWayMs: UInt32(min(max(clock.roundTripMs / 2, 0), 10_000))) } }
        case .left:
            if group != nil { end(because: tr("You are no longer in the group.")) }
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
            guard let entry else { stopPlayer(); return }
            model?.showGroupNeighbours()
            if isNew || entry != former { open(entry, at: Double(startTicks) / ticksPerSecond) }
        case .command(let kind, let entryId, let positionTicks, let whenMs, let emittedMs):
            // Two of them can cross on the way: the last one sent counts.
            guard emittedMs >= commandDate, entryId == entry || kind == .stop else { return }
            commandDate = emittedMs
            let position = Double(positionTicks) / ticksPerSecond
            switch kind {
            case .play: playing = .running(from: position, since: Double(whenMs))
            case .pause, .seek: playing = .paused(at: position)
            case .stop: stopPlayer(); return
            }
            // Not open yet: the last command is carried out as soon as it is.
            if readyEntry == entry { carryOut(kind, position: position, when: Double(whenMs)) }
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
        Task {
            var ids = [movie.id]
            if movie.itemType == "Episode", let seriesId = movie.seriesId, let episodes = try? await client.seriesEpisodes(seriesId: seriesId),
               let place = episodes.firstIndex(where: { $0.id == movie.id }) {
                ids = episodes[place...].prefix(50).map(\.id)
            }
            guard self.client === client, group != nil else { return }
            await resumeFollowing(client)
            await ask { try await client.syncSetQueue(itemIds: ids, index: 0, startTicks: ticks(seconds)) }
        }
    }

    private func resumeFollowing(_ client: JellyfinClient) async {
        guard !isFollowing else { return }
        isFollowing = true
        updateControls()
        await ask { try await client.syncIgnoreWait(ignore: false) }
    }

    /// The user closed the player: the others go on, and no longer wait for this one.
    func playerClosed() {
        guard isActive else { return }
        isFollowing = false
        updateControls()
        readyEntry = nil
        openTask?.cancel()
        commandTask?.cancel()
        request { try await $0.syncIgnoreWait(ignore: true) }
    }

    private func request(_ body: @escaping @Sendable (JellyfinClient) async throws -> Void) {
        guard let client else { return }
        Task { await ask { try await body(client) } }
    }

    private func ask(_ body: () async throws -> Void) async {
        do { try await body() } catch { if group != nil { notify(Self.message(for: error), "exclamationmark.triangle") } }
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
        openTask?.cancel()
        commandTask?.cancel()
        // Not a choice of this user: they follow the group for its next video.
        queue = []
        if isFollowing, model?.playback != nil { model?.playback = nil }
    }

    private func open(_ entry: String, at seconds: Double) {
        guard let client, let item = queue.first(where: { $0.entryId == entry }) else { return }
        playing = .paused(at: seconds)
        readyEntry = nil
        commandTask?.cancel()
        openTask?.cancel()
        openTask = Task {
            await resumeFollowing(client)
            let movie = try? await client.itemDetails(itemId: item.itemId)
            guard !Task.isCancelled, self.entry == entry else { return }
            guard let movie, !movie.isAudio else {
                isFollowing = false
                updateControls()
                problem = movie == nil ? tr("This video could not be opened.") : tr("The group is listening to music: Playfin only follows videos.")
                await ask { try await client.syncIgnoreWait(ignore: true) }
                return
            }
            if model?.playback?.movie.id == movie.id, engine != nil {
                engine?.pause()
                engine?.setSpeed(1)
                engine?.seek(absolute: seconds)
            } else {
                model?.openForGroup(movie, at: seconds)
            }
            guard let place = await placeOnceReady(near: seconds, limit: 90), !Task.isCancelled, self.entry == entry else { return }
            readyEntry = entry
            await report(place, isReady: true)
            // A command came meanwhile.
            if case .running(let position, let since) = playing { carryOut(.play, position: position, when: since) }
        }
    }

    /// Waits until the player shows its picture at this position, without waiting for the network. A stream that cannot
    /// start exactly there is given as it is after a while: the server then says where to go.
    private func placeOnceReady(near seconds: Double, limit: Double) async -> PlayerPlace? {
        let deadline = Date().addingTimeInterval(limit)
        var settledSince: Date?
        while !Task.isCancelled, Date() < deadline {
            if let place = await placeIfShown(), !place.isBusy {
                if abs(place.seconds - seconds) < 0.45 || place.isAtEnd { return place }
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
        guard let client, let entry else { return }
        let state = SyncPlayerState(
            entryId: entry, positionTicks: ticks(place.seconds), isPlaying: !place.isPaused, whenMs: Int64(serverTime(place.date))
        )
        await ask { try await client.syncReport(state: state, isReady: isReady) }
    }

    // MARK: Carrying out the commands

    private func carryOut(_ kind: SyncCommandKind, position: Double, when: Double) {
        commandTask?.cancel()
        guard isFollowing else { return }
        commandTask = Task {
            switch kind {
            case .play: await start(from: position, at: when)
            case .pause:
                await wait(until: when)
                guard !Task.isCancelled, let engine else { return }
                engine.pause()
                engine.setSpeed(1)
                if let place = await engine.readPlace(), !Task.isCancelled, abs(place.seconds - position) > 0.2 { engine.seek(absolute: position) }
            case .seek:
                guard let engine else { return }
                engine.pause()
                engine.setSpeed(1)
                engine.seek(absolute: position)
                if let place = await placeOnceReady(near: position, limit: 60), !Task.isCancelled { await report(place, isReady: true) }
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
        } else if place.isPaused {
            let expected = position + (serverTime() - when) / 1000
            // A short delay is made up for by the speed.
            if abs(place.seconds - expected) > 1 { engine?.seek(absolute: expected) }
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
            guard !place.isAtEnd else { return }
            if place.isBusy {
                stalls += 1
                if stalls >= patience { await askToWait(at: place); return }
                continue
            }
            stalls = 0
            let expected = position + (serverTime(place.date) - since) / 1000
            // The others are at the end: nothing left to catch up with.
            if let duration = model?.videoController?.duration, duration > 0, expected > duration - 1 { continue }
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
    private func askToWait(at place: PlayerPlace) async {
        playing = .paused(at: place.seconds)
        engine?.pause()
        engine?.setSpeed(1)
        await report(place, isReady: false)
        while !Task.isCancelled {
            if let place = await engine?.readPlace(), !place.isBusy {
                if !Task.isCancelled { await report(place, isReady: true) }
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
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
