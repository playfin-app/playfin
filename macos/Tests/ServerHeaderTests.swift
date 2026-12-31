import os
import XCTest
@testable import Playfin

/// Headers for a server behind a gate.
@MainActor
final class ServerHeaderTests: AppTestCase {
    private let secret = ServerHeader(name: "CF-Access-Client-Secret", value: "s3cret, with a comma")

    override func tearDown() {
        MainActor.assumeIsolated { HeaderStore.forget(allBut: []) }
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
        HeaderStore.forget(allBut: ["https://jellyfin.example.com"])
        XCTAssertEqual(names("https://old.example.com"), [], "the address was removed")
        XCTAssertEqual(names("https://jellyfin.example.com"), ["cf-access-client-secret"])
        XCTAssertTrue(HeaderStore.save([], for: "https://jellyfin.example.com"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAnAddressIsKnownHoweverItIsWritten() throws {
        XCTAssertTrue(HeaderStore.save([secret], for: "https://Media.example.com:443/jellyfin/"))
        XCTAssertEqual(HeaderStore.headers(of: "https://media.example.com/seerr"), [secret], "the same server")
        HeaderStore.forget(allBut: ["https://media.example.com"])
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
            return RedirectGuard.cleaned(next, after: request).value(forHTTPHeaderField: secret.name)
        }
        XCTAssertNil(try after("https://cdn.example.net/a.jpg"))
        XCTAssertEqual(try after("https://jellyfin.example.com/b.jpg"), secret.value)
        XCTAssertNil(try after("http://jellyfin.example.com/a.jpg"), "no longer encrypted")
        // Removed by the user while the request was on its way.
        XCTAssertTrue(HeaderStore.save([], for: "https://jellyfin.example.com"))
        XCTAssertNil(try after("https://cdn.example.net/a.jpg"))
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
}
