import Foundation

/// Connection that brings the messages of the group. Another one takes its place in the tests.
@MainActor
protocol SyncConnection: AnyObject {
    /// Ends when the connection is lost or closed.
    var messages: AsyncStream<String> { get }
    func send(_ text: String)
    func close()
}

/// Web socket of the Jellyfin server.
@MainActor
final class SyncSocket: SyncConnection {
    let messages: AsyncStream<String>
    private let task: URLSessionWebSocketTask
    private let session: URLSession

    init(_ request: SocketRequest) throws {
        guard let url = URL(string: request.url) else { throw URLError(.badURL) }
        // The headers of a server behind a gate go with it, like the token: never in the address.
        var urlRequest = URLRequest(toServer: url)
        urlRequest.setValue(request.authorization, forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        let task = session.webSocketTask(with: urlRequest)
        self.session = session
        self.task = task
        messages = AsyncStream { continuation in
            // Nobody listens any more: nothing must keep the connection open.
            continuation.onTermination = { _ in task.cancel(with: .goingAway, reason: nil) }
            Task.detached {
                while true {
                    guard let message = try? await task.receive() else { break }
                    if case .string(let text) = message { continuation.yield(text) }
                }
                continuation.finish()
            }
        }
        task.resume()
    }

    /// What cannot be sent says that the connection is dead: `messages` ends at once, not minutes later.
    func send(_ text: String) { task.send(.string(text)) { [task] error in if error != nil { task.cancel() } } }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }
}

/// The token goes with the request: it is not taken anywhere else.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
}
