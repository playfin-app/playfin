import SwiftUI
import Network
import os
import XCTest
@testable import Playfin

/// Offline mode, server probes, network changes and error handling.
final class ConnectivityTests: AppTestCase {
    @MainActor
    func testOfflineModeBlocksPlaybackAndShowsAlert() {
        let model = AppModel()
        model.isServerUnreachable = true
        XCTAssertTrue(model.isServerUnreachable)

        let movie = Movie(
            id: "mov-offline-1",
            name: "Offline Movie",
            sortName: nil,
            productionYear: 2024,
            premiereDate: nil,
            runTimeTicks: nil,
            container: nil,
            overview: nil,
            communityRating: nil,
            criticRating: nil,
            officialRating: nil,
            genres: [],
            dateCreated: nil,
            people: [],
            userData: nil,
            seriesName: nil,
            seriesId: nil,
            seasonId: nil,
            seasonName: nil,
            indexNumber: nil,
            parentIndexNumber: nil,
            itemType: "Movie",
            width: nil,
            height: nil,
            primaryBlurHash: nil,
            primaryImageAspectRatio: nil
        )

        model.play(movie)
        XCTAssertNil(model.playback)
        XCTAssertNotNil(model.offlineAlertMessage)
        XCTAssertTrue(model.offlineAlertMessage?.contains("server") == true)
    }

    @MainActor
    func testProbeAndRecoverUnauthorizedTransitionsToLogin() async throws {
        SessionStore.setServiceName("com.playfin.app.test.\(UUID().uuidString)")
        defer {
            SessionStore.delete()
            SessionStore.setServiceName(nil)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let server = try await MockHttpServer.start(statusCode: 401)
        defer { server.stop() }

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "srv-401-test",
            userId: "user-401",
            accessToken: "token-401"
        )
        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)

        let model = AppModel()
        model.client = client
        model.screen = .library
        model.isServerUnreachable = true

        let result = await model.probeAndRecover(skipAddressSelection: true)

        XCTAssertEqual(result, .terminal)
        XCTAssertEqual(model.screen, .login)
        XCTAssertEqual(model.loginError, "Your session has expired. Please sign in again.")
        XCTAssertFalse(model.isServerUnreachable)
        XCTAssertNil(model.client)
    }

    @MainActor
    func testNetworkPathUpdateUnauthorizedTransitionsToLoginWithoutProber() async throws {
        SessionStore.setServiceName("com.playfin.app.test.\(UUID().uuidString)")
        defer {
            SessionStore.delete()
            SessionStore.setServiceName(nil)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-net-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let server = try await MockHttpServer.start(handler: { request in
            if request.contains("/System/Info/Public") {
                return (200, "{\"Id\": \"srv-net-401\", \"ServerName\": \"Test\", \"Version\": \"10.9.0\"}")
            } else {
                return (401, "")
            }
        })
        defer { server.stop() }

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "srv-net-401",
            userId: "user-net-401",
            accessToken: "token-net-401"
        )
        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library
        model.isServerUnreachable = false

        let addr = ServerAddress(url: "http://127.0.0.1:\(server.port)", label: "Local", priority: 1, isLocal: true)
        let profile = ServerProfile(
            serverId: "srv-net-401",
            serverName: "Test",
            userId: "user-net-401",
            userName: "Tester",
            userAvatarTag: nil,
            addresses: [addr],
            isPrimary: true
        )
        try ProfileStore.saveProfile(profile)

        await model.handleNetworkPathUpdate(isSatisfied: true)

        XCTAssertEqual(model.screen, .login)
        XCTAssertEqual(model.loginError, "Your session has expired. Please sign in again.")
        XCTAssertFalse(model.isServerUnreachable)
        XCTAssertNil(model.client)
    }

    @MainActor
    func testProbeAndRecoverStaleClientDoesNotLogoutNewSession() async throws {
        SessionStore.setServiceName("com.playfin.app.test.\(UUID().uuidString)")
        defer {
            SessionStore.delete()
            SessionStore.setServiceName(nil)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-stale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let latch = AsyncLatch()
        let server = try await MockHttpServer.start(handler: { _ in
            latch.requestReceived()
            return (401, "")
        })
        defer {
            latch.unblock()
            server.stop()
        }

        let oldSession = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "old-srv",
            userId: "old-user",
            accessToken: "old-tok"
        )
        let oldClient = JellyfinClient.restore(info: oldSession, cacheDir: tempDir.path)

        let newSession = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "new-srv",
            userId: "new-user",
            accessToken: "new-tok"
        )
        let newClient = JellyfinClient.restore(info: newSession, cacheDir: tempDir.path)

        let model = AppModel()
        model.client = oldClient
        model.screen = .library

        let probeTask = Task { @MainActor in
            await model.probeAndRecover(skipAddressSelection: true)
        }

        try await latch.waitForRequest()
        // Client swapped while old client probe request is in flight
        model.client = newClient
        latch.unblock()

        let result = await probeTask.value
        XCTAssertEqual(result, .terminal)
        // Stale client 401 must not logout or wipe the new session
        XCTAssertEqual(model.screen, .library)
        XCTAssertEqual(model.client?.sessionInfo()?.userId, "new-user")
        XCTAssertNil(model.loginError)
    }

    @MainActor
    func testProbeAndRecoverServerErrorSetsAlertAndReturnsTerminal() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-server-err-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let server = try await MockHttpServer.start(statusCode: 500)
        defer { server.stop() }

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "err-srv",
            userId: "err-user",
            accessToken: "err-tok"
        )
        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library

        let result = await model.probeAndRecover(skipAddressSelection: true)
        XCTAssertEqual(result, .terminal)
        XCTAssertFalse(model.isServerUnreachable)
        XCTAssertEqual(model.offlineAlertMessage, "Server error: the server encountered an error.")
    }

    @MainActor
    func testProbeAndRecoverHomeCancellationWithNetworkFailureDoesNotSetOfflineOrAlert() async throws {
        SessionStore.setServiceName("com.playfin.app.test.\(UUID().uuidString)")
        defer {
            SessionStore.delete()
            SessionStore.setServiceName(nil)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-cancel-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let latch = AsyncLatch()
        let server = try await MockHttpServer.start(handler: { _ in
            latch.requestReceived()
            return (200, "{\"Items\":[]}")
        })
        defer {
            latch.unblock()
            server.stop()
        }

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "srv-cancel-home",
            userId: "usr-cancel-home",
            accessToken: "tok-cancel-home"
        )
        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library

        var caughtError: Error?
        model.onProbeErrorCaught = { caughtError = $0 }

        let task = Task { @MainActor in
            await model.probeAndRecover(skipAddressSelection: true)
        }

        try await latch.waitForRequest()
        task.cancel()
        server.stop()
        latch.unblock()

        let result = await task.value
        XCTAssertEqual(result, .terminal)
        XCTAssertNotNil(caughtError, "Must prove the in-flight call failed with a typed error while cancelled")
        if case .Network = caughtError as? JellyfinError {}
        else if case .ServerUnreachable = caughtError as? JellyfinError {}
        else { XCTFail("Expected .Network or .ServerUnreachable, got \(String(describing: caughtError))") }
        XCTAssertFalse(model.isServerUnreachable)
        XCTAssertNil(model.offlineAlertMessage)
        XCTAssertNil(model.loginError)
    }

    @MainActor
    func testProbeAndRecoverAddressSelectionCancellationWithNetworkFailureDoesNotSetOfflineOrAlert() async throws {
        SessionStore.setServiceName("com.playfin.app.test.\(UUID().uuidString)")
        defer {
            SessionStore.delete()
            SessionStore.setServiceName(nil)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-cancel-addr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let latch = AsyncLatch()
        let server = try await MockHttpServer.start(handler: { _ in
            latch.requestReceived()
            return (200, "{\"Id\":\"srv-cancel-addr\",\"ServerName\":\"Test\",\"Version\":\"10.9.0\"}")
        })
        defer {
            latch.unblock()
            server.stop()
        }

        let addr1 = ServerAddress(url: "http://127.0.0.1:\(server.port)", label: "Primary", priority: 1, isLocal: true)
        let addr2 = ServerAddress(url: "http://127.0.0.1:\(server.port)/alt", label: "Secondary", priority: 2, isLocal: true)
        let profile = ServerProfile(
            serverId: "srv-cancel-addr",
            serverName: "Test",
            userId: "usr-cancel-addr",
            userName: "Tester",
            userAvatarTag: nil,
            addresses: [addr1, addr2],
            isPrimary: true
        )
        try ProfileStore.saveProfile(profile)

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "srv-cancel-addr",
            userId: "usr-cancel-addr",
            accessToken: "tok-cancel-addr"
        )
        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library

        var caughtError: Error?
        model.onProbeErrorCaught = { caughtError = $0 }

        let task = Task { @MainActor in
            await model.probeAndRecover(skipAddressSelection: false)
        }

        try await latch.waitForRequest()
        task.cancel()
        server.stop()
        latch.unblock()

        let result = await task.value
        XCTAssertEqual(result, .terminal)
        XCTAssertNotNil(caughtError, "Must prove the in-flight call failed with a typed error while cancelled")
        if case .Network = caughtError as? JellyfinError {}
        else if case .ServerUnreachable = caughtError as? JellyfinError {}
        else { XCTFail("Expected .Network or .ServerUnreachable, got \(String(describing: caughtError))") }
        XCTAssertFalse(model.isServerUnreachable)
        XCTAssertNil(model.offlineAlertMessage)
        XCTAssertNil(model.loginError)
    }

    @MainActor
    func testNetworkPathUpdateCancellationWithNetworkErrorDoesNotSetOfflineOrStartProber() async throws {
        SessionStore.setServiceName("com.playfin.app.test.\(UUID().uuidString)")
        defer {
            SessionStore.delete()
            SessionStore.setServiceName(nil)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-cancel-net-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let latch = AsyncLatch()
        let server = try await MockHttpServer.start(handler: { _ in
            latch.requestReceived()
            return (200, "{\"Id\":\"srv-cancel-net\",\"ServerName\":\"Test\",\"Version\":\"10.9.0\"}")
        })
        defer {
            latch.unblock()
            server.stop()
        }

        let addr = ServerAddress(url: "http://127.0.0.1:\(server.port)", label: "Primary", priority: 1, isLocal: true)
        let profile = ServerProfile(
            serverId: "srv-cancel-net",
            serverName: "Test",
            userId: "usr-cancel-net",
            userName: "Tester",
            userAvatarTag: nil,
            addresses: [addr],
            isPrimary: true
        )
        try ProfileStore.saveProfile(profile)

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "srv-cancel-net",
            userId: "usr-cancel-net",
            accessToken: "tok-cancel-net"
        )
        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library
        model.isServerUnreachable = false

        var caughtError: Error?
        model.onProbeErrorCaught = { caughtError = $0 }

        let task = Task { @MainActor in
            await model.handleNetworkPathUpdate(isSatisfied: true)
        }

        try await latch.waitForRequest()
        task.cancel()
        server.stop()
        latch.unblock()

        await task.value
        XCTAssertNotNil(caughtError, "Must prove onNetworkChanged failed with a typed error while cancelled")
        if case .Network = caughtError as? JellyfinError {}
        else if case .ServerUnreachable = caughtError as? JellyfinError {}
        else { XCTFail("Expected .Network or .ServerUnreachable, got \(String(describing: caughtError))") }
        XCTAssertFalse(model.isServerUnreachable)
        XCTAssertNil(model.offlineAlertMessage)
        XCTAssertNil(model.loginError)
    }

    @MainActor
    func testProbeAndRecoverUnauthorizedDuringCancellationLogsOutAndClearsSession() async throws {
        SessionStore.setServiceName("com.playfin.app.test.\(UUID().uuidString)")
        defer {
            SessionStore.delete()
            SessionStore.setServiceName(nil)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-cancel-unauth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let latch = AsyncLatch()
        let server = try await MockHttpServer.start(handler: { _ in
            latch.requestReceived()
            return (401, "")
        })
        defer {
            latch.unblock()
            server.stop()
        }

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "srv-cancel-unauth",
            userId: "usr-cancel-unauth",
            accessToken: "tok-cancel-unauth"
        )
        SessionStore.save(session)
        XCTAssertNotNil(SessionStore.load())

        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library

        var caughtError: Error?
        model.onProbeErrorCaught = { caughtError = $0 }

        let task = Task { @MainActor in
            await model.probeAndRecover(skipAddressSelection: true)
        }

        try await latch.waitForRequest()
        task.cancel()
        latch.unblock() // Mock returns 401 while task is cancelled

        let result = await task.value
        XCTAssertEqual(result, .terminal)
        XCTAssertNotNil(caughtError)
        if case .Unauthorized = caughtError as? JellyfinError {
            // Expected
        } else {
            XCTFail("Expected .Unauthorized, got \(String(describing: caughtError))")
        }
        // Auth failure must never be swallowed on cancellation (Pitfall 1)
        XCTAssertEqual(model.screen, .login)
        XCTAssertEqual(model.loginError, "Your session has expired. Please sign in again.")
        XCTAssertNil(SessionStore.load())
        XCTAssertNil(model.client)
    }

    @MainActor
    func testProbeAndRecoverServerErrorDuringCancellationDoesNotSetAlert() async throws {
        SessionStore.setServiceName("com.playfin.app.test.\(UUID().uuidString)")
        defer {
            SessionStore.delete()
            SessionStore.setServiceName(nil)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-cancel-500-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let latch = AsyncLatch()
        let server = try await MockHttpServer.start(handler: { _ in
            latch.requestReceived()
            return (500, "")
        })
        defer {
            latch.unblock()
            server.stop()
        }

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "srv-cancel-500",
            userId: "usr-cancel-500",
            accessToken: "tok-cancel-500"
        )
        SessionStore.save(session)
        XCTAssertNotNil(SessionStore.load())

        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library

        var caughtError: Error?
        model.onProbeErrorCaught = { caughtError = $0 }

        let task = Task { @MainActor in
            await model.probeAndRecover(skipAddressSelection: true)
        }

        try await latch.waitForRequest()
        task.cancel()
        latch.unblock()

        let result = await task.value
        XCTAssertEqual(result, .terminal)
        XCTAssertNotNil(caughtError)
        if case .ServerError = caughtError as? JellyfinError {}
        else {
            XCTFail("Expected .ServerError, got \(String(describing: caughtError))")
        }
        // If the task was cancelled, a server error does not present a terminal error alert popup
        XCTAssertNil(model.offlineAlertMessage)
        XCTAssertNil(model.loginError)
        XCTAssertNotNil(SessionStore.load(), "Session must remain intact on server error during cancellation")
        XCTAssertNotNil(model.client, "Client must remain intact on server error during cancellation")
    }

    @MainActor
    func testHandleAsyncOperationErrorUnauthorizedLogsOutEvenIfTaskCancelled() async throws {
        SessionStore.setServiceName("com.playfin.app.test.\(UUID().uuidString)")
        defer {
            SessionStore.delete()
            SessionStore.setServiceName(nil)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-dispatch-unauth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:8096",
            serverId: "srv-dispatch-unauth",
            userId: "usr-dispatch-unauth",
            accessToken: "tok-dispatch-unauth"
        )
        SessionStore.save(session)
        XCTAssertNotNil(SessionStore.load())

        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library

        var caughtError: Error?
        model.onProbeErrorCaught = { caughtError = $0 }

        let task = Task { @MainActor in
            _ = model.handleAsyncOperationError(JellyfinError.Unauthorized(message: "expired"), for: client) {
                XCTFail("onNetworkError should not be called for Unauthorized")
                return .offline
            }
        }
        task.cancel()
        await task.value

        XCTAssertNotNil(caughtError)
        if case .Unauthorized = caughtError as? JellyfinError {}
        else {
            XCTFail("Expected .Unauthorized, got \(String(describing: caughtError))")
        }
        XCTAssertEqual(model.screen, .login)
        XCTAssertEqual(model.loginError, "Your session has expired. Please sign in again.")
        XCTAssertNil(SessionStore.load())
        XCTAssertNil(model.client)
    }

    @MainActor
    func testHandleAsyncOperationErrorNetworkErrorWhenCancelledReturnsTerminalWithoutOfflineCallback() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-dispatch-net-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:8096",
            serverId: "srv-dispatch-net",
            userId: "usr-dispatch-net",
            accessToken: "tok-dispatch-net"
        )
        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library

        var offlineCalled = false
        var outcome: AppModel.HandledErrorOutcome?

        let task = Task { @MainActor in
            outcome = model.handleAsyncOperationError(JellyfinError.Network(message: "timeout"), for: client) {
                offlineCalled = true
                return .offline
            }
        }
        task.cancel()
        await task.value

        XCTAssertEqual(outcome, .terminal)
        XCTAssertFalse(offlineCalled, "Network error during cancellation must not trigger offline transition")
    }

    @MainActor
    func testProbeAndRecoverServerMismatchStopsProberAndSetsAlert() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-mismatch-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Server returns public info with a mismatched ID
        let server = try await MockHttpServer.start(statusCode: 200, responseBody: "{\"Id\": \"rogue-srv\", \"ServerName\": \"Rogue\", \"Version\": \"10.9.0\"}")
        defer { server.stop() }

        let addr = ServerAddress(url: "http://127.0.0.1:\(server.port)", label: "Local", priority: 1, isLocal: true)
        let profile = ServerProfile(
            serverId: "expected-srv",
            serverName: "Expected",
            userId: "user-1",
            userName: "Alice",
            userAvatarTag: nil,
            addresses: [addr, ServerAddress(url: "http://127.0.0.1:\(server.port)/alt", label: "Alt", priority: 2, isLocal: true)],
            isPrimary: true
        )
        try ProfileStore.saveProfile(profile)

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "expected-srv",
            userId: "user-1",
            accessToken: "token-1"
        )
        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library

        let result = await model.probeAndRecover(skipAddressSelection: false)
        XCTAssertEqual(result, .terminal)
        XCTAssertFalse(model.isServerUnreachable)
        XCTAssertEqual(model.offlineAlertMessage, "Warning: the detected server does not match the configured server.")
    }

    @MainActor
    func testNetworkPathUpdateServerMismatchStopsProberAndSetsAlert() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-test-mismatch-net-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(tempDir)
        defer {
            ProfileStore.setStorageDirectory(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Server returns mismatched server ID
        let server = try await MockHttpServer.start(statusCode: 200, responseBody: "{\"Id\": \"rogue-srv\", \"ServerName\": \"Rogue\", \"Version\": \"10.9.0\"}")
        defer { server.stop() }

        let addr = ServerAddress(url: "http://127.0.0.1:\(server.port)", label: "Local", priority: 1, isLocal: true)
        let profile = ServerProfile(
            serverId: "expected-srv",
            serverName: "Expected",
            userId: "user-1",
            userName: "Alice",
            userAvatarTag: nil,
            addresses: [addr],
            isPrimary: true
        )
        try ProfileStore.saveProfile(profile)

        let session = SessionInfo(
            serverUrl: "http://127.0.0.1:\(server.port)",
            serverId: "expected-srv",
            userId: "user-1",
            accessToken: "token-1"
        )
        let client = JellyfinClient.restore(info: session, cacheDir: tempDir.path)
        let model = AppModel()
        model.client = client
        model.screen = .library
        model.startBackgroundProber()

        await model.handleNetworkPathUpdate(isSatisfied: true)

        XCTAssertFalse(model.isServerUnreachable)
        XCTAssertEqual(model.offlineAlertMessage, "Warning: the detected server does not match the configured server.")
    }

    @MainActor
    func testNetworkEventsAreDeduplicated() {
        let model = AppModel()
        model.scheduleNetworkPathUpdate(isSatisfied: true, signature: "a") // initial state: ignored
        model.scheduleNetworkPathUpdate(isSatisfied: true, signature: "a") // identical: ignored
        // No crash nor induced offline state without a session.
        XCTAssertFalse(model.isServerUnreachable)
    }
}

/// What must survive a change of profile, address or network: the right session, the right address, the positions
/// reached offline.
@MainActor
final class SessionContinuityTests: AppTestCase {
    private var dir: URL!
    private let deadURL = "http://127.0.0.1:9"

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-continuity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ProfileStore.setStorageDirectory(dir)
        SessionStore.setServiceName("com.playfin.app.test.\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        SessionStore.delete()
        SessionStore.setServiceName(nil)
        ProfileStore.setStorageDirectory(nil)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Fixtures

    /// Jellyfin server with nothing in its libraries. `answer` replaces some answers (nil: the default one).
    private func startServer(
        id: String = "srv", answer: @escaping @Sendable (String) -> (Int, String)? = { _ in nil }
    ) async throws -> MockHttpServer {
        try await MockHttpServer.start(handler: { request in
            let line = request.components(separatedBy: "\r\n").first ?? ""
            if let custom = answer(request) { return custom }
            if line.contains("/System/Info/Public") { return (200, #"{"Id":"\#(id)","ServerName":"\#(id)","Version":"10.10.0"}"#) }
            if line.contains("/Users/AuthenticateByName") {
                return (200, #"{"AccessToken":"tok-ben","ServerId":"\#(id)","User":{"Id":"ben","Name":"Ben"}}"#)
            }
            if line.contains("/Items/Latest") { return (200, "[]") }
            return (200, #"{"Items":[],"TotalRecordCount":0}"#)
        })
    }

    private func url(_ server: MockHttpServer) -> String { "http://127.0.0.1:\(server.port)" }

    private func session(_ url: String, server: String = "srv", user: String = "ana", token: String = "tok") -> SessionInfo {
        SessionInfo(serverUrl: url, serverId: server, userId: user, accessToken: token)
    }

    private func openModel(_ session: SessionInfo) -> AppModel {
        let model = AppModel()
        let client = JellyfinClient.restore(info: session, cacheDir: dir.path)
        model.client = client
        model.screen = .library
        model.openDownloads(for: client)
        return model
    }

    private func saveProfile(
        server: String = "srv", user: String = "ana", addresses: [String], isPrimary: Bool = true, forced: String? = nil
    ) throws {
        try ProfileStore.saveProfile(ServerProfile(
            serverId: server, serverName: server, userId: user, userName: user, userAvatarTag: nil,
            addresses: addresses.enumerated().map {
                ServerAddress(url: $1, label: "Address \($0 + 1)", priority: UInt32($0 + 1), isLocal: true)
            },
            isPrimary: isPrimary, forcedAddress: forced
        ))
    }

    private func movie(_ id: String = "m", minutes: Double = 0) -> Movie {
        var item = makeItem(id: id, type: "Movie")
        item.runTimeTicks = ticks(2 * 3600)
        item.userData = UserData(playbackPositionTicks: ticks(minutes * 60), played: false, playedPercentage: nil)
        return item
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), what)
    }

    // MARK: Addresses

    func testTheOpenProfileSwitchesAddressEvenIfItIsNotThePrimaryOne() async throws {
        let server = try await startServer(id: "srv-2")
        defer { server.stop() }
        try saveProfile(server: "srv-1", addresses: [deadURL])
        try saveProfile(server: "srv-2", user: "ben", addresses: [deadURL, url(server)], isPrimary: false)
        let model = openModel(session(deadURL, server: "srv-2", user: "ben"))

        let result = await model.probeAndRecover()

        XCTAssertEqual(result, .recovered)
        XCTAssertEqual(model.client?.serverUrl(), url(server))
        model.reset()
    }

    func testAForcedAddressIsKeptWhenTheNetworkChanges() async throws {
        let (best, forced) = (try await startServer(), try await startServer())
        defer { best.stop(); forced.stop() }
        try saveProfile(addresses: [url(best), url(forced)], forced: url(forced))
        let model = openModel(session(url(forced)))

        await model.handleNetworkPathUpdate(isSatisfied: true)
        XCTAssertEqual(model.client?.serverUrl(), url(forced))
        await model.probeAndRecover()
        XCTAssertEqual(model.client?.serverUrl(), url(forced))
        XCTAssertFalse(model.isServerUnreachable)
        model.reset()
    }

    func testAnEditedAddressIsUsedAtOnceAndAfterARelaunch() async throws {
        let server = try await startServer()
        defer { server.stop() }
        try saveProfile(addresses: [deadURL])
        SessionStore.save(session(deadURL))
        let model = openModel(session(deadURL))
        model.isServerUnreachable = true
        model.refreshProfiles()

        try await model.editAddress(forServer: "srv", at: 0, label: "Home", url: url(server))
        XCTAssertEqual(model.client?.serverUrl(), url(server))
        XCTAssertFalse(model.isServerUnreachable)
        model.reset()

        let relaunched = AppModel()
        await relaunched.start()
        try await wait("signed in at the new address") { relaunched.screen == .library }
        XCTAssertEqual(relaunched.client?.serverUrl(), url(server))
        XCTAssertFalse(relaunched.isServerUnreachable)
        relaunched.reset()
    }

    // MARK: Sessions

    func testSigningInToAnotherServerShowsNothingOfTheOpenProfile() async throws {
        let server = try await startServer(id: "srv-ben")
        defer { server.stop() }
        let model = openModel(session(deadURL))
        let secret = tinyMovie("ana-movie", name: "Ana's movie")
        model.movies = [secret]
        model.moviesLoadedAt = Date()
        model.featured = [secret]
        model.audioSiblingsByItemId = ["x": [secret]]
        model.remember([secret])
        let loads = model.libraryLoadGeneration

        model.beginAddServer()
        let signedIn = await model.login(server: url(server), username: "ben", password: "x")

        XCTAssertTrue(signedIn)
        XCTAssertEqual(model.activeProfileKey, "srv-ben:ben")
        XCTAssertTrue(model.movies.isEmpty)
        XCTAssertNil(model.moviesLoadedAt)
        XCTAssertTrue(model.featured.isEmpty)
        XCTAssertTrue(model.audioSiblingsByItemId.isEmpty)
        XCTAssertNil(model.movie(id: "ana-movie"))
        XCTAssertGreaterThan(model.libraryLoadGeneration, loads, "a library still loading for Ana is ignored")
        XCTAssertTrue(model.promptSecondaryAddress, "still offered for a new server")
        model.reset()
    }

    func testALateRefusalOfTheOldSessionDoesNotSignOutTheNewOne() async throws {
        let latch = AsyncLatch()
        let server = try await MockHttpServer.start(handler: { request in
            if request.contains("/UserPlayedItems/") { latch.requestReceived() }
            return (401, "")
        })
        defer { server.stop() }
        let model = openModel(session(url(server)))
        let item = movie()
        let watched = Task { await model.setWatched(item, watched: true) }
        try await latch.waitForRequest()

        model.reset()
        let ben = session(deadURL, server: "srv-ben", user: "ben")
        SessionStore.save(ben)
        model.client = JellyfinClient.restore(info: ben, cacheDir: dir.path)
        model.screen = .library
        latch.unblock()
        await watched.value

        XCTAssertEqual(SessionStore.load()?.userId, "ben")
        XCTAssertEqual(model.screen, .library)
        XCTAssertNil(model.movie(id: "m"), "nothing of Ana in Ben's app")
    }

    func testARefusedSessionIsSeenWhenOpeningASeries() async throws {
        let server = try await startServer(answer: { $0.contains("/Shows/") ? (401, "") : nil })
        defer { server.stop() }
        let model = openModel(session(url(server)))
        _ = await model.seasons(for: "series")
        XCTAssertEqual(model.screen, .login)
        XCTAssertNil(model.client)
        XCTAssertEqual(model.loginError, "Your session has expired. Please sign in again.")
    }

    /// "Add a server…" while a slow server is still opening the profile: the sign-in screen stays.
    func testAddingAServerIsNotInterruptedByTheOpeningProfile() async throws {
        let latch = AsyncLatch()
        let server = try await startServer(answer: { request in
            if request.contains("/UserItems/Resume") { latch.requestReceived() }
            return nil
        })
        defer { server.stop() }
        try saveProfile(addresses: [url(server)])
        SessionStore.save(session(url(server)))
        let model = AppModel()
        await model.start()
        try await latch.waitForRequest()
        model.beginAddServer()
        latch.unblock()
        try await wait("home received") { !model.isChoosingFeatured }
        XCTAssertEqual(model.screen, .login)

        // Signed in: its library shows, and "Cancel" does not come back at the next sign-in.
        let signedIn = await model.login(server: url(server), username: "ben", password: "x")
        XCTAssertTrue(signedIn)
        XCTAssertEqual(model.screen, .library)
        XCTAssertFalse(model.isAddingProfile)
        model.reset()
    }

    func testDownloadsUseTheNewSessionAfterSigningInAgain() async throws {
        let headers = OSAllocatedUnfairLock(initialState: [String]())
        let server = try await startServer(answer: { request in
            guard request.contains("/Download") else { return nil }
            headers.withLock { $0.append(request) }
            return (200, "video")
        })
        defer { server.stop() }
        let user = UUID().uuidString
        let model = openModel(session(url(server), user: user, token: "old"))
        model.reset()
        let client = JellyfinClient.restore(info: session(url(server), user: user, token: "new"), cacheDir: dir.path)
        model.client = client
        model.openDownloads(for: client)

        model.downloads.download([movie("dl")])
        try await wait("downloaded") { model.downloads.downloadedIds.contains("dl") }
        XCTAssertTrue(headers.withLock { list in list.allSatisfy { $0.contains(#"Token="new""#) } })
        model.downloads.remove("dl")
        model.reset()
    }

    // MARK: Positions reached offline

    func testAnOfflinePositionIsKeptEvenAfterARelaunch() throws {
        let ana = session(deadURL, user: UUID().uuidString)
        let model = openModel(ana)
        let old = movie(minutes: 10)
        model.setHome(Home(resume: [old], nextUp: [], latest: []))
        model.isServerUnreachable = true
        model.reportProgress(old, seconds: 30 * 60, isPaused: false)
        model.reportStopped(old, seconds: 40 * 60)
        XCTAssertEqual(model.movie(id: "m")?.resumeSeconds, 2400)
        XCTAssertEqual(model.resume.first?.resumeSeconds, 2400)
        model.reset()

        // The saved home still holds the old position.
        let relaunched = openModel(ana)
        relaunched.setHome(Home(resume: [old], nextUp: [], latest: []))
        XCTAssertEqual(relaunched.movie(id: "m")?.resumeSeconds, 2400)
        XCTAssertEqual(relaunched.resume.first?.resumeSeconds, 2400)

        // Finished offline: no longer to be continued.
        relaunched.isServerUnreachable = true
        relaunched.reportStopped(old, seconds: 119 * 60)
        XCTAssertTrue(relaunched.resume.isEmpty)
        XCTAssertEqual(relaunched.movie(id: "m")?.isWatched, true)
        // Nor proposed as the next episode, now and at the next launch.
        relaunched.setHome(Home(resume: [], nextUp: [old], latest: []))
        XCTAssertTrue(relaunched.toContinue.isEmpty)
        relaunched.reset()
    }

    func testANextEpisodeFinishedOfflineIsNoLongerProposed() {
        let model = openModel(session(deadURL, user: UUID().uuidString))
        let next = movie()
        model.setHome(Home(resume: [], nextUp: [next], latest: []))
        XCTAssertEqual(model.toContinue.map(\.id), ["m"])
        model.isServerUnreachable = true
        model.reportStopped(next, seconds: 119 * 60)
        XCTAssertTrue(model.toContinue.isEmpty)
        model.reset()
    }

    func testRefreshSendsTheReportsMadeOffline() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let model = openModel(session(url(server), user: UUID().uuidString))
        model.isServerUnreachable = true
        model.reportStopped(movie(), seconds: 40 * 60)
        XCTAssertEqual(model.downloads.manager?.pendingReportCount(), 1)

        await model.refresh()

        XCTAssertFalse(model.isServerUnreachable)
        XCTAssertEqual(model.downloads.manager?.pendingReportCount(), 0)
        XCTAssertTrue(model.downloads.pendingPositions.isEmpty)
        model.reset()
    }

    /// Watched elsewhere since: the server's position wins, in the app too.
    func testAMoreRecentPositionOfTheServerReplacesTheOfflineOne() async throws {
        let item = #"{"Id":"m","Name":"m","Type":"Movie","RunTimeTicks":72000000000,"#
            + #""UserData":{"PlaybackPositionTicks":36000000000,"LastPlayedDate":"2099-01-01T00:00:00Z"}}"#
        let server = try await startServer(answer: { request in
            request.contains("ids=m") ? (200, #"{"Items":[\#(item)]}"#) : nil
        })
        defer { server.stop() }
        let model = openModel(session(url(server), user: UUID().uuidString))
        model.isServerUnreachable = true
        model.reportStopped(movie(), seconds: 40 * 60)
        XCTAssertEqual(model.movie(id: "m")?.resumeSeconds, 2400)

        await model.refresh()
        XCTAssertEqual(model.movie(id: "m")?.resumeSeconds, 3600)
        model.reset()
    }

    /// A slow progress report that fails once the network is gone must not replace the stop report kept meanwhile.
    func testALateFailureDoesNotReplaceAMoreRecentReport() async throws {
        let latch = AsyncLatch()
        let server = try await startServer(answer: { request in
            guard request.contains("/Sessions/Playing/Progress") else { return nil }
            latch.requestReceived()
            return (500, "")
        })
        defer { server.stop() }
        let model = openModel(session(url(server), user: UUID().uuidString))
        model.reportProgress(movie(), seconds: 60 * 60, isPaused: false)
        try await latch.waitForRequest()
        model.isServerUnreachable = true
        model.reportStopped(movie(), seconds: 61 * 60)
        latch.unblock()
        await model.lastReport?.value
        XCTAssertEqual(model.downloads.pendingPositions["m"], ticks(61 * 60))
        XCTAssertEqual(model.downloads.manager?.pendingPositions().first?.positionTicks, ticks(61 * 60))
        model.reset()
    }

    /// A player closed as soon as it opened: the server must see the start, then the stop, both at the right position.
    func testReportsArriveInOrder() async throws {
        let received = OSAllocatedUnfairLock(initialState: [String]())
        let server = try await startServer(answer: { request in
            guard let line = request.components(separatedBy: "\r\n").first, line.contains("/Sessions/Playing") else { return nil }
            if !line.contains("Stopped") { Thread.sleep(forTimeInterval: 0.2) } // the first ones are slow
            received.withLock { $0.append(line.components(separatedBy: " ")[1].replacingOccurrences(of: "/Sessions/Playing", with: "")) }
            return (204, "")
        })
        defer { server.stop() }
        let model = openModel(session(url(server), user: UUID().uuidString))
        model.reportStart(movie(), seconds: 1206)
        model.reportProgress(movie(), seconds: 1207, isPaused: false)
        model.reportStopped(movie(), seconds: 1208)
        await model.lastReport?.value
        XCTAssertEqual(received.withLock { $0 }, ["", "/Stopped"], "in order, without the position already out of date")
        model.reset()
    }

    func testMarkingAsWatchedReplacesAnOfflinePosition() async throws {
        let server = try await startServer()
        defer { server.stop() }
        let model = openModel(session(url(server), user: UUID().uuidString))
        model.isServerUnreachable = true
        model.reportStopped(movie(), seconds: 40 * 60)
        model.isServerUnreachable = false
        let current = try XCTUnwrap(model.movie(id: "m"))
        await model.setWatched(current, watched: true)
        XCTAssertEqual(model.movie(id: "m")?.isWatched, true)
        XCTAssertEqual(model.downloads.manager?.pendingReportCount(), 0)

        // Refused by the server: the offline position is not lost.
        server.stop()
        model.isServerUnreachable = true
        model.reportStopped(movie(), seconds: 40 * 60)
        await model.setWatched(try XCTUnwrap(model.movie(id: "m")), watched: true)
        XCTAssertEqual(model.movie(id: "m")?.resumeSeconds, 2400)
        XCTAssertEqual(model.downloads.manager?.pendingReportCount(), 1)
        model.reset()
    }
}
