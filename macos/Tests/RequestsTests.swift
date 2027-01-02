import os
import XCTest
@testable import Playfin

/// Request server (Seerr): a single fake server plays both it and Jellyfin.
@MainActor
final class RequestsTests: AppTestCase {
    private struct Fake {
        var takesCodes = true
        var codeAnswer: Int?
        /// Answers of a proxy in front of the server, of the server that does not take the account, and of Jellyfin.
        var statusAnswer = 200
        var signInAnswer = 200
        var isJellyfinSessionValid = true
        var isSessionValid = true
        var mayRequest = true
        var key: String? = "ours"
        /// What the library has become of the film asked for.
        var filmInfo = "null"
        var log: [String] = []
    }

    /// Addresses in the file of the app.
    private var savedAddresses: [String] {
        let data = try? Data(contentsOf: AppPaths.supportDirectory.appendingPathComponent("requests.json"))
        let all = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: [String: Any]] ?? [:]
        return all.values.flatMap { [$0["address"] as? String].compactMap { $0 } + ($0["otherAddresses"] as? [String] ?? []) }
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
                case "GET /api/v1/settings/public": return (200, state.key.map { #"{"vapidPublic":"\#($0)"}"# } ?? "{}")
                case "POST /api/v1/auth/logout": return (200, "{}")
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
                case "GET /api/v1/movie/2":
                    return allowed(#"{"id":2,"title":"Dune (1984)","releaseDate":"1984-12-14","runtime":137,"genres":[{"name":"Adventure"}],"#
                        + #""mediaInfo":\#(state.filmInfo)}"#)
                case "GET /api/v1/movie/2/recommendations":
                    return allowed(#"{"results":[{"id":1,"title":"Dune","mediaInfo":{"status":5,"jellyfinMediaId":"abc"}},{"id":3,"title":"Other"}]}"#)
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
        XCTAssertEqual(savedAddresses, [address])

        // At the next launch, and for another profile.
        let later = RequestsModel()
        later.open(profile: "someone")
        XCTAssertNil(later.address)
        later.open(profile: "me")
        XCTAssertTrue(later.isSignedIn)
        let found = try await later.missingTitles("dune")
        XCTAssertEqual(found.map(\.title), ["Dune (1984)", "Dune: Prophecy"], "not what the library has")
        XCTAssertEqual(found.map(RequestText.canRequest), [true, true])
        try await later.request(found[0])
        XCTAssertEqual(found.map { later.current($0).status }, [.pending, .partlyAvailable], "where it is shown, and there only")

        let former = later.disconnect()
        await former?.signOut()
        XCTAssertNil(later.address)
        XCTAssertEqual(savedAddresses, [])
        await waitUntil { state.withLock { $0.log.contains("POST /api/v1/auth/logout") } }
        XCTAssertTrue(state.withLock { $0.log.contains("POST /api/v1/auth/logout") })
    }

    /// Before asking for a title: its presentation, and others like it.
    func testThePresentationOfATitle() async throws {
        let (model, address, state) = try await start()
        _ = try await model.requests.connect(to: address, approvedBy: try XCTUnwrap(model.client))
        let details = try await model.requests.details(id: 2, kind: .movie)
        XCTAssertEqual(RequestText.summary(of: details), [tr("Film"), "1984", tr("\(2) hr \(17) min"), "Adventure"])
        XCTAssertEqual(details.title.route, .requestable(id: 2, kind: .movie, name: "Dune (1984)"))
        XCTAssertEqual(details.similar.map(\.route), [.movie("abc"), .requestable(id: 3, kind: .movie, name: "Other")], "what the library has opens there")
        try await model.requests.request(details.title)
        XCTAssertEqual(model.requests.current(details.title).status, .pending)
        XCTAssertFalse(RequestText.canRequest(model.requests.current(details.title)), "not twice")
        // Arrived since: the newer answer counts, also for the list that is still on screen.
        state.withLock { $0.filmInfo = #"{"status":5,"jellyfinMediaId":"new"}"# }
        _ = try await model.requests.details(id: 2, kind: .movie)
        XCTAssertEqual(model.requests.current(details.title).route, .movie("new"))
        state.withLock { $0.filmInfo = "null" }
        _ = try await model.requests.details(id: 2, kind: .movie)
        XCTAssertEqual(model.requests.current(details.title).status, .none, "the request was withdrawn")

        try await model.requests.request(details.title)
        model.requests.close()
        XCTAssertEqual(model.requests.current(details.title).status, .none, "another profile starts anew")
        model.requests.open(profile: "me")
        try await model.requests.request(details.title)
        XCTAssertEqual(model.requests.current(details.title).status, .pending)

        state.withLock { $0.isSessionValid = false }
        do {
            _ = try await model.requests.details(id: 2, kind: .movie)
            XCTFail("expired")
        } catch JellyfinError.NotLoggedIn {}
        _ = model.requests.disconnect()
        XCTAssertEqual(model.requests.current(details.title).status, .none, "the next server may not know this request")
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

    /// The same server at another address, or something else. It keeps what it was asked.
    private func startOther(key: String) async throws -> (MockHttpServer, String, OSAllocatedUnfairLock<[String]>) {
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let server = try await MockHttpServer.start(handler: { request in
            asked.withLock { $0.append(request.lowercased()) }
            if request.hasPrefix("GET /api/v1/settings/public") { return (200, #"{"vapidPublic":"\#(key)"}"#) }
            return (200, #"{"results":[{"id":9,"mediaType":"movie","title":"From outside"}]}"#)
        })
        addTeardownBlock { server.stop() }
        return (server, "http://127.0.0.1:\(server.port)", asked)
    }

    /// At home and away: the one that answers, and the session never goes to something else.
    func testASecondAddress() async throws {
        let (model, home, _) = try await start()
        let requests = model.requests
        _ = try await requests.connect(to: home, approvedBy: try XCTUnwrap(model.client))
        let (_, outside, askedOutside) = try await startOther(key: "ours")
        let (_, stranger, askedStranger) = try await startOther(key: "other")

        let refused = try await requests.addAddress(stranger)
        XCTAssertEqual(refused, .refused)
        XCTAssertEqual(savedAddresses, [home])
        do {
            _ = try await requests.addAddress("ftp://example.com")
            XCTFail("not an address")
        } catch JellyfinError.InvalidInput {}
        let added = try await requests.addAddress(outside)
        XCTAssertEqual(added, .added)
        XCTAssertEqual(requests.addresses, [home, outside])
        XCTAssertEqual(savedAddresses, [home, outside])
        XCTAssertFalse(askedOutside.withLock { $0.contains { $0.contains("cookie:") } }, "asked who it is, without the session")

        // Away, at the next launch: nobody at the first address.
        try requests.removeAddress(home)
        let unanswered = try await requests.addAddress("http://127.0.0.1:1")
        XCTAssertEqual(unanswered, .addedWithoutAnswer)
        let later = RequestsModel()
        later.open(profile: "me")
        XCTAssertTrue(later.isSignedIn)
        XCTAssertEqual(later.addresses, [outside, "http://127.0.0.1:1"])
        let found = try await later.missingTitles("dune")
        XCTAssertEqual(found.map(\.title), ["From outside"])
        XCTAssertTrue(askedOutside.withLock { $0.contains { $0.contains("cookie: connect.sid=abc") } })
        XCTAssertFalse(askedStranger.withLock { $0.contains { $0.contains("cookie:") } })

        try later.removeAddress("http://127.0.0.1:1")
        try later.removeAddress(outside)
        XCTAssertEqual(later.addresses, [outside], "the last one only goes with the session")
    }

    /// The local address belongs to something else on the network of a café.
    func testTheAddressIsCheckedAgainOnAnotherNetwork() async throws {
        let (model, address, state) = try await start()
        _ = try await model.requests.connect(to: address, approvedBy: try XCTUnwrap(model.client))
        _ = try await model.requests.missingTitles("dune")
        state.withLock { ($0.key, $0.log) = ("other", []) }
        model.scheduleNetworkPathUpdate(isSatisfied: true, signature: "true-en0")
        do {
            _ = try await model.requests.missingTitles("dune")
            XCTFail("not this server")
        } catch JellyfinError.ServerUnreachable {}
        XCTAssertEqual(state.withLock { $0.log }, ["GET /api/v1/settings/public"])
        XCTAssertTrue(model.requests.isSignedIn, "only for now")
        state.withLock { $0.key = "ours" }
        let found = try await model.requests.missingTitles("dune")
        XCTAssertEqual(found.count, 2)
    }

    /// Signing in again keeps both addresses, unless it is another server.
    func testSigningInAgainKeepsTheAddresses() async throws {
        let (model, address, state) = try await start()
        let (requests, client) = (model.requests, try XCTUnwrap(model.client))
        _ = try await requests.connect(to: address, approvedBy: client)
        let (_, outside, _) = try await startOther(key: "ours")
        _ = try await requests.addAddress(outside)
        state.withLock { $0.isSessionValid = false }
        _ = try? await requests.missingTitles("dune")
        XCTAssertFalse(requests.isSignedIn)
        XCTAssertEqual(requests.addresses, [address, outside])
        state.withLock { $0.isSessionValid = true }
        let again = try await requests.connect(to: address, approvedBy: client)
        XCTAssertEqual(again, .signedIn)
        XCTAssertEqual(savedAddresses, [address, outside])

        // Installed again: it is another server, whose address is the same.
        state.withLock { ($0.key, $0.isSessionValid) = ("new", false) }
        requests.networkChanged()
        let other = try await requests.connect(to: address, approvedBy: client)
        XCTAssertEqual(other, .signedIn)
        XCTAssertEqual(savedAddresses, [address])
    }

    /// Written before there could be two addresses.
    func testAFileOfTheFormerVersion() async throws {
        let (_, address, _) = try await start()
        let file = AppPaths.supportDirectory.appendingPathComponent("requests.json")
        try Data(#"{"me":{"address":"\#(address)","session":"connect.sid=abc"}}"#.utf8).write(to: file)
        let requests = RequestsModel()
        requests.open(profile: "me")
        XCTAssertTrue(requests.isSignedIn)
        XCTAssertEqual(requests.addresses, [address])
        _ = try await requests.missingTitles("dune")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(#""serverKey":"ours""#), "kept as soon as it is known")
        let (_, outside, _) = try await startOther(key: "ours")
        let added = try await requests.addAddress(outside)
        XCTAssertEqual(added, .added)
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
        XCTAssertEqual(savedAddresses, [])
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
        XCTAssertEqual(savedAddresses, [])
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
