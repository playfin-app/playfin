import os
import XCTest
@testable import Playfin

/// Request server (Seerr): a single fake server plays both it and Jellyfin.
@MainActor
final class RequestsTests: AppTestCase {
    private struct Fake {
        var takesCodes = true
        var isSessionValid = true
        var mayRequest = true
        var log: [String] = []
    }

    override func tearDown() {
        MainActor.assumeIsolated { try? FileManager.default.removeItem(at: AppPaths.supportDirectory.appendingPathComponent("requests.json")) }
        super.tearDown()
    }

    private func start() async throws -> (AppModel, String, OSAllocatedUnfairLock<Fake>) {
        let state = OSAllocatedUnfairLock(initialState: Fake())
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: " HTTP/").first ?? ""
            let hasCookie = request.lowercased().contains("cookie: connect.sid=abc")
            return state.withLock { state in
                state.log.append(line)
                func allowed(_ answer: String) -> (Int, String) { hasCookie && state.isSessionValid ? (200, answer) : (403, "{}") }
                switch line.components(separatedBy: "?")[0] {
                case "GET /api/v1/status": return (200, #"{"version":"3.1.0"}"#)
                case "POST /api/v1/auth/jellyfin/quickconnect/initiate":
                    return state.takesCodes ? (200, #"{"code":"123456","secret":"s"}"#) : (404, "{}")
                case "POST /QuickConnect/Authorize": return (200, "true")
                case "POST /api/v1/auth/jellyfin/quickconnect/authenticate": return (200, "{}")
                case "POST /api/v1/auth/jellyfin": return request.contains("right") ? (200, "{}") : (401, "{}")
                case "GET /api/v1/auth/me": return allowed("{}")
                case "GET /api/v1/search":
                    return allowed(#"{"results":[{"id":1,"mediaType":"movie","title":"Dune","releaseDate":"2021-09-15","mediaInfo":{"status":5}},"#
                        + #"{"id":2,"mediaType":"movie","title":"Dune (1984)","releaseDate":"1984-12-14"},"#
                        + #"{"id":2,"mediaType":"tv","name":"Dune: Prophecy","firstAirDate":"2024-11-17","mediaInfo":{"status":4}}]}"#)
                case "POST /api/v1/request": return state.mayRequest ? allowed(#"{"media":{"status":2}}"#) : (403, "{}")
                default: return (200, #"{"Items":[],"TotalRecordCount":0}"#)
                }
            }
        }, cookie: "connect.sid=abc")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-req-\(UUID().uuidString)")
        addTeardownBlock {
            server.stop()
            try? FileManager.default.removeItem(at: dir)
        }
        let model = makeLibraryModel(server: server, tempDir: dir)
        model.requests.open(profile: "me")
        return (model, "http://127.0.0.1:\(server.port)", state)
    }

    func testTheJellyfinAccountApprovesTheSignIn() async throws {
        let (model, address, state) = try await start()
        let requests = model.requests
        let outcome = try await requests.connect(to: address + "/", approvedBy: try XCTUnwrap(model.client))
        XCTAssertEqual(outcome, .signedIn)
        XCTAssertTrue(requests.isSignedIn)
        XCTAssertTrue(state.withLock { $0.log.contains("POST /QuickConnect/Authorize?code=123456") })
        let file = AppPaths.supportDirectory.appendingPathComponent("requests.json")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(RequestsModel.savedAddresses, [address])

        // At the next launch, and for another profile.
        let later = RequestsModel()
        later.open(profile: "someone")
        XCTAssertNil(later.address)
        later.open(profile: "me")
        XCTAssertTrue(later.isSignedIn)
        let found = try await later.missingTitles("dune")
        XCTAssertEqual(found.map(\.title), ["Dune (1984)", "Dune: Prophecy"], "not what the library has")
        XCTAssertEqual(found.map(RequestText.canRequest), [true, true])
        let status = try await later.request(found[0])
        XCTAssertEqual(status, .pending)

        later.disconnect()
        XCTAssertNil(later.address)
        XCTAssertEqual(RequestsModel.savedAddresses, [])
        await waitUntil { state.withLock { $0.log.contains("POST /api/v1/auth/logout") } }
        XCTAssertTrue(state.withLock { $0.log.contains("POST /api/v1/auth/logout") })
    }

    func testAnOldServerAsksForThePassword() async throws {
        let (model, address, state) = try await start()
        state.withLock { $0.takesCodes = false }
        let outcome = try await model.requests.connect(to: address, approvedBy: try XCTUnwrap(model.client))
        XCTAssertEqual(outcome, .needsPassword)
        XCTAssertFalse(model.requests.isSignedIn)
        do {
            _ = try await model.requests.connect(to: address, username: "me", password: "wrong")
            XCTFail("refused")
        } catch JellyfinError.Unauthorized {}
        let second = try await model.requests.connect(to: address, username: "me", password: "right")
        XCTAssertEqual(second, .signedIn)
        let saved = try String(contentsOf: AppPaths.supportDirectory.appendingPathComponent("requests.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("right"), "the password is not kept")
    }

    /// 403 is the answer to an expired session as well as to a refusal.
    func testAnExpiredSessionIsNotARefusal() async throws {
        let (model, address, state) = try await start()
        _ = try await model.requests.connect(to: address, approvedBy: try XCTUnwrap(model.client))
        let title = RequestableTitle(id: 2, kind: .movie, title: "Dune", year: nil, overview: "", posterUrl: nil, status: .none)
        state.withLock { $0.mayRequest = false }
        do {
            _ = try await model.requests.request(title)
            XCTFail("refused")
        } catch JellyfinError.Forbidden {}
        XCTAssertTrue(model.requests.isSignedIn)

        state.withLock { $0.isSessionValid = false }
        do {
            _ = try await model.requests.missingTitles("dune")
            XCTFail("expired")
        } catch JellyfinError.NotLoggedIn {}
        XCTAssertFalse(model.requests.isSignedIn)
        XCTAssertEqual(model.requests.address, address, "to sign in again")
        let later = RequestsModel()
        later.open(profile: "me")
        XCTAssertFalse(later.isSignedIn)
        XCTAssertEqual(later.address, address)
    }

    func testAnotherProfileDoesNotGetTheSession() async throws {
        let (model, address, _) = try await start()
        let client = try XCTUnwrap(model.client)
        let connecting = Task { try await model.requests.connect(to: address, approvedBy: client) }
        await Task.yield()
        model.requests.open(profile: "other")
        let outcome = try await connecting.value
        XCTAssertEqual(outcome, .abandoned)
        XCTAssertFalse(model.requests.isSignedIn)
        XCTAssertEqual(RequestsModel.savedAddresses, [])
    }

    func testTexts() {
        XCTAssertNil(RequestText.status(.none))
        for status in [RequestStatus.pending, .processing, .partlyAvailable, .available, .refused] {
            XCTAssertNotNil(RequestText.status(status))
        }
        XCTAssertNotEqual(
            RequestText.message(for: JellyfinError.Forbidden(message: "")), RequestText.message(for: JellyfinError.NotLoggedIn(message: ""))
        )
    }
}
