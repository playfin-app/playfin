import os
import XCTest
@testable import Playfin

/// Headers for a server behind a gate.
@MainActor
final class ServerHeaderTests: AppTestCase {
    private let secret = ServerHeader(name: "CF-Access-Client-Secret", value: "s3cret, with a comma")

    override func tearDown() {
        try? FileManager.default.removeItem(at: AppPaths.supportDirectory.appendingPathComponent("headers.json"))
        MainActor.assumeIsolated { HeaderStore.load() }
        super.tearDown()
    }

    private func names(_ address: String) -> [String] { serverHeaders(url: address).map { $0.name.lowercased() }.sorted() }

    func testHeadersAreKeptInAPrivateFile() throws {
        XCTAssertTrue(HeaderStore.save([secret], for: "https://jellyfin.example.com/"))
        let file = AppPaths.supportDirectory.appendingPathComponent("headers.json")
        let rights = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(rights, 0o600)
        XCTAssertEqual(HeaderStore.headers(of: "https://jellyfin.example.com"), [secret])
        XCTAssertEqual(names("https://jellyfin.example.com/Items/1/Images/Primary?tag=x"), ["cf-access-client-secret"])
        XCTAssertEqual(names("https://other.example.com/"), [], "for this address only")

        // As at the next launch.
        setServerHeaders(all: [])
        XCTAssertEqual(names("https://jellyfin.example.com/"), [])
        HeaderStore.load()
        XCTAssertEqual(names("https://jellyfin.example.com/"), ["cf-access-client-secret"])

        XCTAssertTrue(HeaderStore.save([secret], for: "https://old.example.com"))
        XCTAssertTrue(HeaderStore.save([secret], for: "https://new.example.com"))
        HeaderStore.forget(["https://old.example.com", "https://jellyfin.example.com"], unlessIn: ["https://jellyfin.example.com/web"])
        XCTAssertEqual(names("https://new.example.com"), ["cf-access-client-secret"], "just typed, for a server that is being added")
        XCTAssertTrue(HeaderStore.save([], for: "https://new.example.com"))
        XCTAssertEqual(names("https://old.example.com"), [], "the address was removed")
        XCTAssertEqual(names("https://jellyfin.example.com"), ["cf-access-client-secret"])
        XCTAssertTrue(HeaderStore.save([], for: "https://jellyfin.example.com"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAnAddressIsKnownHoweverItIsWritten() throws {
        XCTAssertTrue(HeaderStore.save([secret], for: "https://Media.example.com:443/jellyfin/"))
        XCTAssertEqual(HeaderStore.headers(of: "https://media.example.com/seerr"), [secret], "the same server")
        HeaderStore.forget(["https://media.example.com/jellyfin"], unlessIn: ["https://media.example.com/seerr"])
        XCTAssertEqual(HeaderStore.headers(of: "https://media.example.com"), [secret])
        XCTAssertEqual(names("http://media.example.com/"), [], "never in clear")
        for nowhere in ["", "  ", "https://"] { XCTAssertFalse(HeaderStore.save([secret], for: nowhere), nowhere) }
    }

    func testADamagedFileIsNotWrittenOver() throws {
        let folder = AppPaths.supportDirectory
        try Data("{broken".utf8).write(to: folder.appendingPathComponent("headers.json"))
        XCTAssertTrue(HeaderStore.save([secret], for: "https://jellyfin.example.com"))
        let aside = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("headers.json.damaged") }
        XCTAssertEqual(aside.count, 1)
        for name in aside { try FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    func testARedirectionDoesNotTakeTheHeadersAlong() throws {
        XCTAssertTrue(HeaderStore.save([secret], for: "https://jellyfin.example.com"))
        let home = try XCTUnwrap(URL(string: "https://jellyfin.example.com/a.jpg"))
        let request = URLRequest(toServer: home)
        XCTAssertEqual(request.value(forHTTPHeaderField: secret.name), secret.value)
        func after(_ address: String) throws -> String? {
            var next = request
            next.url = try XCTUnwrap(URL(string: address))
            return RedirectGuard.cleaned(next).value(forHTTPHeaderField: secret.name)
        }
        XCTAssertNil(try after("https://cdn.example.net/a.jpg"))
        XCTAssertEqual(try after("https://jellyfin.example.com/b.jpg"), secret.value)
        XCTAssertNil(try after("http://jellyfin.example.com/a.jpg"), "no longer encrypted")
        // Removed by the user while the request was on its way.
        XCTAssertTrue(HeaderStore.save([], for: "https://jellyfin.example.com"))
        XCTAssertNil(try after("https://cdn.example.net/a.jpg"))
    }

    /// From a server without headers to one that has some, then to a third one: each only gets its own.
    func testSeveralRedirectionsInARow() async throws {
        let asked = OSAllocatedUnfairLock<[Int: String]>(initialState: [:])
        func server(_ number: Int, sendsTo next: MockHttpServer?) async throws -> MockHttpServer {
            let port = next?.port
            return try await MockHttpServer.start(handler: { request in
                asked.withLock { $0[number] = request.lowercased() }
                return port.map { (302, "http://127.0.0.1:\($0)/next") } ?? (200, "")
            })
        }
        let third = try await server(3, sendsTo: nil)
        let second = try await server(2, sendsTo: third)
        let first = try await server(1, sendsTo: second)
        defer { for server in [first, second, third] { server.stop() } }
        XCTAssertTrue(HeaderStore.save([secret], for: "http://127.0.0.1:\(second.port)"))
        let session = URLSession(configuration: .ephemeral, delegate: RedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(first.port)/a.jpg"))
        _ = try await session.data(for: URLRequest(toServer: url))
        XCTAssertEqual(asked.withLock { $0.mapValues { $0.contains("s3cret") } }, [1: false, 2: true, 3: false])
    }

    /// The end of a session can take a long time: headers typed again meanwhile are not those of the former one.
    func testHeadersTypedAgainStay() throws {
        XCTAssertTrue(HeaderStore.save([secret], for: "https://jellyfin.example.com"))
        XCTAssertTrue(HeaderStore.save([secret], for: "https://other.example.com"))
        let signedOut = HeaderStore.changes
        XCTAssertTrue(HeaderStore.save([secret], for: "https://jellyfin.example.com"))
        HeaderStore.forget(["https://jellyfin.example.com", "https://other.example.com"], unlessIn: [], asOf: signedOut)
        XCTAssertEqual(names("https://jellyfin.example.com"), ["cf-access-client-secret"])
        XCTAssertEqual(names("https://other.example.com"), [])
    }

    /// Pages, pictures and the player: everything that goes to the server has them.
    func testEveryRequestHasThem() async throws {
        let asked = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])
        let server = try await MockHttpServer.start(handler: { request in
            let path = request.components(separatedBy: " ").dropFirst().first ?? ""
            asked.withLock { $0[path.components(separatedBy: "?")[0]] = request.lowercased().contains("cf-access-client-secret: s3cret, with a comma") }
            return (200, #"{"Items":[],"TotalRecordCount":0}"#)
        })
        defer { server.stop() }
        let address = "http://127.0.0.1:\(server.port)"
        XCTAssertTrue(HeaderStore.save([secret], for: address))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jn-headers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = makeLibraryModel(server: server, tempDir: dir)
        let client = try XCTUnwrap(model.client)
        _ = try await client.search(term: "x", limit: 5)
        _ = try? await model.validateServerURL(address)
        _ = try? await ImageCache(diskCacheURL: dir).loadImage(forKey: "k", from: URL(string: "\(address)/picture"))
        XCTAssertEqual(asked.withLock { $0 }, ["/Items": true, "/System/Info/Public": true, "/picture": true])
        XCTAssertTrue(try client.playbackHeader().hasSuffix(#",cf-access-client-secret: s3cret\, with a comma"#), "for mpv")
    }

    /// What mpv really sends: a comma separates its fields, and a backslash is one of the value.
    func testThePlayerSendsThem() async throws {
        let video = try await TestVideo.make(seconds: 1)
        let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
        let server = try await MockHttpServer.start(file: { request in
            asked.withLock { $0.append(request) }
            return video
        })
        defer { server.stop() }
        let address = "http://127.0.0.1:\(server.port)"
        let odd = ServerHeader(name: "X-Odd", value: #"back\slash"#)
        XCTAssertTrue(HeaderStore.save([secret, odd], for: address))
        let session = SessionInfo(serverUrl: address, serverId: "s", userId: "u", accessToken: "the-token")
        let client = JellyfinClient.restore(info: session, cacheDir: FileManager.default.temporaryDirectory.path)
        let film = makeItem(id: "film", type: "Movie")
        let player = RealPlayer(movie: film)
        defer { player.close() }
        player.view.play(Playback(
            movie: film, url: client.streamUrl(itemId: "film", sourceId: nil), httpHeader: try client.playbackHeader(), startSeconds: 0, subtitles: []
        ))
        await waitUntil { player.controller.isVideoShown }
        let lines = try XCTUnwrap(asked.withLock { $0.first }).components(separatedBy: "\r\n")
        XCTAssertTrue(lines.contains { $0.lowercased() == "cf-access-client-secret: s3cret, with a comma" }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.lowercased() == #"x-odd: back\slash"# }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains(#"Token="the-token""#) })
    }
}
