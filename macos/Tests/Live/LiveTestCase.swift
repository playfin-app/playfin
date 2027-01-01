import XCTest
@testable import Playfin

/// Tests against the real Jellyfin server of `scripts/e2e/server.sh`: what the fake servers of the other tests cannot tell.
/// Skipped without its address: `TEST_RUNNER_PLAYFIN_LIVE_SERVER=http://127.0.0.1:18096` (see `scripts/e2e/live.sh`).
@MainActor
class LiveTestCase: AppTestCase {
    private struct Account: Decodable {
        let name: String
        let password: String
    }

    enum Who: String { case admin, viewer, friend }

    private(set) var address = ""
    private var folder = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        try await super.setUp()
        guard let given = ProcessInfo.processInfo.environment["PLAYFIN_LIVE_SERVER"], !given.isEmpty else {
            throw XCTSkip("PLAYFIN_LIVE_SERVER not set")
        }
        // Destructive tests and passwords in the open: only for the test server of this Mac.
        guard given.hasPrefix("http://127.0.0.1:") else { return XCTFail("only the test server of this Mac: \(given)") }
        address = given
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("jn-live-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        if !address.isEmpty { try? FileManager.default.removeItem(at: folder) }
        try await super.tearDown()
    }

    /// Signed in with its own session, as from another Mac: the cache of each one holds its own device identifier.
    func client(_ who: Who) async throws -> JellyfinClient {
        // Given by the script, not read in the project: macOS asks the user before an app opens their Documents folder, again
        // after each build.
        let given = try XCTUnwrap(ProcessInfo.processInfo.environment["PLAYFIN_LIVE_ACCOUNTS"], "see scripts/e2e/live.sh")
        let all = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(given.utf8)) as? [String: Any])
        let account = try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: try XCTUnwrap(all[who.rawValue])))
        let cache = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let client = JellyfinClient(serverUrl: address, cacheDir: cache.path)
        try await client.login(username: account.name, password: account.password)
        addTeardownBlock { try? await client.logout() }
        return client
    }

    func model(_ who: Who) async throws -> AppModel {
        let model = AppModel()
        model.client = try await client(who)
        model.isSessionReady = true
        return model
    }

    func item(_ name: String, _ client: JellyfinClient) async throws -> Movie {
        let found = try await client.search(term: name, limit: 20)
        return try XCTUnwrap(found.first { $0.name == name }, "\(name) is not on the server: \(found.map(\.name))")
    }
}

/// The app with a real player, without its windows: does what `NativePlayerView` does with each new stream.
@MainActor
final class LivePlayer {
    let model: AppModel
    let player: RealPlayer
    var controller: PlayerController { player.controller }
    private var following: Task<Void, Never>?

    init(_ model: AppModel, _ movie: Movie) {
        self.model = model
        player = RealPlayer(movie: movie)
        model.videoController = player.controller
        let player = player
        following = Task { [weak model] in
            var file: String?
            while !Task.isCancelled {
                if let playback = model?.playback, playback.url != player.view.currentURL {
                    if file != nil, file != playback.fileKey { player.controller.resetForNewItem() }
                    file = playback.fileKey
                    player.view.play(playback)
                    player.controller.prepare(for: playback)
                }
                // The separate files come a little after the video.
                if let files = model?.pendingSubtitles, !files.isEmpty { player.view.addSubtitles(files) }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
    }

    func number(_ property: String) -> Double? { Double(player.view.mpvProperty(property)) }
    func place() async -> Double { await player.view.readPlace()?.seconds ?? -1 }
    var isPaused: Bool { player.view.mpvProperty("pause") == "yes" }

    func close() {
        following?.cancel()
        player.close()
    }
}
