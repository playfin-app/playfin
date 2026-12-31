import Foundation

/// Headers to send to a server behind a gate (Cloudflare Access…), by origin ("https://media.example.com"): the same ones
/// for everything on this server. The core sends them, and gives them for the requests that the app makes itself.
@MainActor
enum HeaderStore {
    private struct Saved: Codable {
        let name: String
        let value: String
    }

    /// Counts the changes made by the user, to know which headers are more recent than a removal that took time.
    private(set) static var changes = 0
    private static var lastChange: [String: Int] = [:]

    private static var file: URL { AppPaths.supportDirectory.appendingPathComponent("headers.json") }

    private static func read() throws -> [String: [Saved]] {
        try SavedFile.read([String: [Saved]].self, at: file).content ?? [:]
    }

    private static func write(_ all: [String: [Saved]]) -> Bool {
        if all.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return true
        }
        guard let data = try? JSONEncoder().encode(all) else { return false }
        return SecretFile.write(data, to: file)
    }

    private static func give(_ all: [String: [Saved]]) {
        setServerHeaders(all: all.map { origin, headers in
            ServerHeaders(address: origin, headers: headers.map { ServerHeader(name: $0.name, value: $0.value) })
        })
    }

    /// Gives the saved headers to the core. Before the first request to a server.
    static func load() { give((try? read()) ?? [:]) }

    static func headers(of address: String) -> [ServerHeader] {
        guard let origin = serverOrigin(address: address), let all = try? read() else { return [] }
        return (all[origin] ?? []).map { ServerHeader(name: $0.name, value: $0.value) }
    }

    /// Replaces the headers of an address, and uses them at once. False if they could not be saved.
    static func save(_ headers: [ServerHeader], for address: String) -> Bool {
        guard let origin = serverOrigin(address: address), var all = try? read() else { return false }
        all[origin] = headers.isEmpty ? nil : headers.map { Saved(name: $0.name, value: $0.value) }
        guard write(all) else { return false }
        changes += 1
        lastChange[origin] = changes
        give(all)
        return true
    }

    /// Addresses removed from the profiles: their secrets go with them, unless another address leads to the same server.
    /// Only those: some may have just been typed for a server that is being added. `change`: value of `changes` at the time
    /// of the removal; headers typed again since then stay.
    static func forget(_ removed: [String], unlessIn used: [String], asOf change: Int = changes) {
        guard let all = try? read() else { return }
        let origins = { (addresses: [String]) in Set(addresses.compactMap { serverOrigin(address: $0) }) }
        let gone = origins(removed).subtracting(origins(used)).filter { lastChange[$0] ?? 0 <= change }
        let remaining = all.filter { !gone.contains($0.key) }
        guard remaining.count != all.count, write(remaining) else { return }
        give(remaining)
    }
}

/// For the requests that do not go through the core.
extension URLRequest {
    /// With the headers of its server.
    init(toServer url: URL) {
        self.init(url: url)
        for header in serverHeaders(url: url.absoluteString) { setValue(header.value, forHTTPHeaderField: header.name) }
    }
}

/// A redirection to another server must not take the headers of the first one along.
final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(Self.cleaned(request))
    }

    /// Without the headers that come from the former address (whatever has become of them since), then with those of the new
    /// one.
    static func cleaned(_ request: URLRequest) -> URLRequest {
        guard let url = request.url else { return request }
        var request = request
        for name in (request.allHTTPHeaderFields ?? [:]).keys { request.setValue(nil, forHTTPHeaderField: name) }
        for header in serverHeaders(url: url.absoluteString) { request.setValue(header.value, forHTTPHeaderField: header.name) }
        return request
    }
}
