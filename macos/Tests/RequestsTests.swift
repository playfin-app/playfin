import os
import XCTest
@testable import Playfin

/// Request server (Seerr): a single fake server plays both it and Jellyfin.
@MainActor
final class RequestsTests: AppTestCase {
    private struct Fake {
        var takesCodes = true
        var codeAnswer: Int?
        /// The logout came with the header of the gate.
        var gateAtLogout: Bool?
        /// Answers of a proxy in front of the server, of the server that does not take the account, and of Jellyfin.
        var statusAnswer = 200
        var signInAnswer = 200
        var isJellyfinSessionValid = true
        var isSessionValid = true
        var mayRequest = true
        var log: [String] = []
    }

    override func tearDown() {
        MainActor.assumeIsolated { try? FileManager.default.removeItem(at: AppPaths.supportDirectory.appendingPathComponent("requests.json")) }
        super.tearDown()
    }

    /// `gate`: called for each request to the request server's status, to stop there.
    private func start(gate: AsyncLatch? = nil) async throws -> (AppModel, String, OSAllocatedUnfairLock<Fake>) {
        let state = OSAllocatedUnfairLock(initialState: Fake())
        let server = try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: " HTTP/").first ?? ""
            if let gate, line.hasPrefix("GET /api/v1/status") { gate.requestReceived() }
            let hasCookie = request.lowercased().contains("cookie: connect.sid=abc")
            return state.withLock { state in
                state.log.append(line)
                func allowed(_ answer: String) -> (Int, String) { hasCookie && state.isSessionValid ? (200, answer) : (403, "{}") }
                switch line.components(separatedBy: "?")[0] {
                case "GET /api/v1/status": return (state.statusAnswer, #"{"version":"3.1.0"}"#)
                case "POST /api/v1/auth/logout":
                    state.gateAtLogout = request.lowercased().contains("x-gate: open")
                    return (200, "{}")
                case "POST /api/v1/auth/jellyfin/quickconnect/initiate":
                    if let code = state.codeAnswer { return (code, "{}") }
                    return state.takesCodes ? (200, #"{"code":"123456","secret":"s"}"#) : (404, "{}")
                case "POST /QuickConnect/Authorize": return state.isJellyfinSessionValid ? (200, "true") : (401, "")
                case "POST /api/v1/auth/jellyfin/quickconnect/authenticate": return (state.signInAnswer, "{}")
                case "GET /Users/Me" where !state.isJellyfinSessionValid: return (401, "")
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

        let former = later.disconnect()
        await former?.signOut()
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

    /// Neither an address that does not answer nor one that sends elsewhere is to be given a password.
    func testOnlyARequestServerAsksForThePassword() async throws {
        let (model, address, state) = try await start()
        let client = try XCTUnwrap(model.client)
        state.withLock { $0.codeAnswer = 302 }
        do {
            _ = try await model.requests.connect(to: address, approvedBy: client)
            XCTFail("sent elsewhere")
        } catch JellyfinError.InvalidInput {}
        do {
            _ = try await model.requests.connect(to: "http://127.0.0.1:1", approvedBy: client)
            XCTFail("nobody there")
        } catch JellyfinError.Unauthorized {
            XCTFail("this would sign the user out")
        } catch {}
        XCTAssertFalse(model.requests.isSignedIn)
    }

    /// "Unauthorized" said by the request server, or by what is in front of it, is not the end of the Jellyfin session.
    func testWhoseSessionIsOver() async throws {
        let (model, address, state) = try await start()
        let client = try XCTUnwrap(model.client)
        for refusal in [Fake(statusAnswer: 401), Fake(signInAnswer: 401)] {
            state.withLock { $0 = refusal }
            do {
                _ = try await model.requests.connect(to: address, approvedBy: client)
                XCTFail("refused")
            } catch JellyfinError.Unauthorized {}
            XCTAssertFalse(model.requests.isSignedIn)
        }
        state.withLock { $0 = Fake(isJellyfinSessionValid: false) }
        let outcome = try await model.requests.connect(to: address, approvedBy: client)
        XCTAssertEqual(outcome, .jellyfinSessionExpired)
    }

    /// The settings were closed, or another address typed.
    func testGivingUpBeforeTheAccountIsGiven() async throws {
        let gate = AsyncLatch()
        let (model, address, state) = try await start(gate: gate)
        let client = try XCTUnwrap(model.client)
        let connecting = Task { try await model.requests.connect(to: address, approvedBy: client) }
        try await gate.waitForRequest()
        connecting.cancel()
        gate.unblock()
        let outcome = try await connecting.value
        XCTAssertEqual(outcome, .abandoned)
        XCTAssertFalse(state.withLock { $0.log.contains { $0.contains("/QuickConnect/") } })
        XCTAssertEqual(RequestsModel.savedAddresses, [])
    }

    /// The headers of the gate are needed to end the session: they go away after it, not before.
    func testDisconnectingForgetsTheHeadersLast() async throws {
        let (model, address, state) = try await start()
        _ = try await model.requests.connect(to: address, approvedBy: try XCTUnwrap(model.client))
        XCTAssertTrue(HeaderStore.save([ServerHeader(name: "X-Gate", value: "open")], for: address))
        model.disconnectRequests()
        XCTAssertNil(model.requests.address)
        await waitUntil { HeaderStore.headers(of: address).isEmpty }
        XCTAssertEqual(HeaderStore.headers(of: address), [])
        XCTAssertEqual(state.withLock { $0.gateAtLogout }, true)
    }

    func testAnotherProfileDoesNotGetTheSession() async throws {
        let gate = AsyncLatch()
        let (model, address, state) = try await start(gate: gate)
        let client = try XCTUnwrap(model.client)
        let connecting = Task { try await model.requests.connect(to: address, approvedBy: client) }
        try await gate.waitForRequest()
        model.requests.open(profile: "other")
        gate.unblock()
        let outcome = try await connecting.value
        XCTAssertEqual(outcome, .abandoned)
        XCTAssertFalse(state.withLock { $0.log.contains { $0.contains("/QuickConnect/") } }, "the account of the former one is not given")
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
