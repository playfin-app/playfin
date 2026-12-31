import Foundation

/// Headers to send to a server behind a gate (Cloudflare Access…), by address. The core sends them, and gives them for
/// the requests that the app makes itself.
enum HeaderStore {
    private struct Saved: Codable {
        let name: String
        let value: String
    }

    private static var file: URL { AppPaths.supportDirectory.appendingPathComponent("headers.json") }

    private static func read() -> [String: [Saved]] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: [Saved]].self, from: data)) ?? [:]
    }

    private static func write(_ all: [String: [Saved]]) -> Bool {
        if all.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return true
        }
        guard let data = try? JSONEncoder().encode(all) else { return false }
        return SecretFile.write(data, to: file)
    }

    /// Gives the saved headers to the core. Before the first request to a server.
    static func load() {
        setServerHeaders(all: read().map { address, headers in
            ServerHeaders(address: address, headers: headers.map { ServerHeader(name: $0.name, value: $0.value) })
        })
    }

    static func headers(of address: String) -> [ServerHeader] {
        (read()[AppModel.normalizeURL(address)] ?? []).map { ServerHeader(name: $0.name, value: $0.value) }
    }

    /// Replaces the headers of an address, and uses them at once. False if they could not be saved.
    static func save(_ headers: [ServerHeader], for address: String) -> Bool {
        var all = read()
        let key = AppModel.normalizeURL(address)
        guard !key.isEmpty else { return false }
        all[key] = headers.isEmpty ? nil : headers.map { Saved(name: $0.name, value: $0.value) }
        guard write(all) else { return false }
        load()
        return true
    }

    /// Addresses removed from the profiles: their secrets go with them.
    static func forget(allBut addresses: [String]) {
        let kept = Set(addresses.map(AppModel.normalizeURL))
        let all = read()
        let remaining = all.filter { kept.contains($0.key) }
        guard remaining.count != all.count, write(remaining) else { return }
        load()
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
        completionHandler(Self.cleaned(request, from: response.url ?? task.originalRequest?.url))
    }

    static func cleaned(_ request: URLRequest, from old: URL?) -> URLRequest {
        guard let old, let new = request.url else { return request }
        var request = request
        for header in serverHeaders(url: old.absoluteString) { request.setValue(nil, forHTTPHeaderField: header.name) }
        // Those of the new address, unless the way there is no longer encrypted.
        guard old.scheme == new.scheme || new.scheme == "https" else { return request }
        for header in serverHeaders(url: new.absoluteString) { request.setValue(header.value, forHTTPHeaderField: header.name) }
        return request
    }
}
