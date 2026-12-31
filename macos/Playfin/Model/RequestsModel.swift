import Foundation
import Observation
import os

/// Request server (Seerr, Jellyseerr) of the open profile: to ask for a film or a series that the library does not have.
/// Its address is typed by the user; nothing is sent anywhere else.
@MainActor
@Observable
final class RequestsModel {
    private struct Saved: Codable {
        let address: String
        /// Cookie of the session: gives access to the account, like a token.
        let session: String?
    }

    enum Outcome: Equatable {
        case signedIn
        /// This request server, or the Jellyfin server, does not take the sign-in with a code.
        case needsPassword
        /// The session of Jellyfin is over: it is its user who must sign in again.
        case jellyfinSessionExpired
        /// Another profile was opened meanwhile, or the user gave up.
        case abandoned
    }

    private(set) var address: String?
    private(set) var isSignedIn = false
    /// This server can hand out the posters, but its administrator has to turn it on.
    private(set) var givesPosters = true
    @ObservationIgnored private var client: RequestClient?
    @ObservationIgnored private var profile: String?
    private let logger = Logger(subsystem: "com.playfin.app", category: "Requests")

    // MARK: File

    private static var file: URL { AppPaths.supportDirectory.appendingPathComponent("requests.json") }

    private static func read() throws -> [String: Saved] {
        try SavedFile.read([String: Saved].self, at: file).content ?? [:]
    }

    private static func save(_ entry: Saved?, for profile: String) -> Bool {
        guard var all = try? read() else { return false }
        all[profile] = entry
        guard let data = try? JSONEncoder().encode(all) else { return false }
        return SecretFile.write(data, to: file)
    }

    /// Addresses in use, whose headers must be kept (see `HeaderStore`).
    static var savedAddresses: [String] { ((try? read()) ?? [:]).values.map(\.address) }

    // MARK: Session

    func open(profile: String) {
        guard profile != self.profile else { return }
        close()
        self.profile = profile
        guard let saved = (try? Self.read())?[profile] else { return }
        address = saved.address
        client = try? RequestClient(address: saved.address, session: saved.session)
        isSignedIn = client != nil && saved.session != nil
    }

    func close() {
        profile = nil
        address = nil
        client = nil
        isSignedIn = false
    }

    /// Signs in with the Jellyfin account, without its password: the request server gives a code, that `jellyfin` approves.
    func connect(to address: String, approvedBy jellyfin: JellyfinClient) async throws -> Outcome {
        let profile = profile
        let candidate = try RequestClient(address: address, session: nil)
        try await candidate.check()
        guard isWanted(by: profile) else { return .abandoned }
        let started: RequestSignIn
        do {
            started = try await candidate.beginSignIn()
        } catch {
            return try Self.outcome(of: error)
        }
        // The account is only given to the server of the profile that asked for it.
        guard isWanted(by: profile) else { return .abandoned }
        do {
            try await jellyfin.quickConnectApprove(code: started.code)
        } catch JellyfinError.Unauthorized {
            // Also the answer of a Jellyfin server without Quick Connect: is the session still good?
            do { _ = try await jellyfin.canDownload() } catch JellyfinError.Unauthorized { return .jellyfinSessionExpired }
            return .needsPassword
        } catch {
            return try Self.outcome(of: error)
        }
        guard isWanted(by: profile) else { return .abandoned }
        try await candidate.finishSignIn(secret: started.secret)
        return try await keep(candidate, for: profile)
    }

    /// The task is cancelled when the user goes elsewhere, or types another address.
    private func isWanted(by profile: String?) -> Bool { profile == self.profile && !Task.isCancelled }

    /// A server that does not know the code, or refuses it, may take a password. One that does not answer, or sends
    /// elsewhere, must not be given any.
    private static func outcome(of error: Error) throws -> Outcome {
        switch error as? JellyfinError {
        case .NotFound, .Forbidden, .Unauthorized, .Decode, .ServerError: return .needsPassword
        default: throw error
        }
    }

    func connect(to address: String, username: String, password: String) async throws -> Outcome {
        let profile = profile
        let candidate = try RequestClient(address: address, session: nil)
        try await candidate.signInWithPassword(username: username, password: password)
        return try await keep(candidate, for: profile)
    }

    private func keep(_ candidate: RequestClient, for profile: String?) async throws -> Outcome {
        guard let profile, isWanted(by: profile) else {
            await candidate.signOut() // a session that nobody would ever close
            return .abandoned
        }
        guard Self.save(Saved(address: candidate.address(), session: candidate.session()), for: profile) else {
            await candidate.signOut()
            throw JellyfinError.Storage(message: "requests.json")
        }
        client = candidate
        address = candidate.address()
        isSignedIn = true
        return .signedIn
    }

    /// Forgets the server. Returns the client to sign out with.
    func disconnect() -> RequestClient? {
        guard let profile else { return nil }
        let client = Self.forget(profile: profile)
        self.client = nil
        address = nil
        isSignedIn = false
        return client
    }

    /// Also for a profile that is not the open one.
    static func forget(profile: String) -> RequestClient? {
        guard let saved = (try? read())?[profile] else { return nil }
        _ = save(nil, for: profile)
        return try? RequestClient(address: saved.address, session: saved.session)
    }

    // MARK: Requests

    /// Titles that the library does not have (entirely).
    func missingTitles(_ text: String) async throws -> [RequestableTitle] {
        guard let client, isSignedIn else { throw JellyfinError.NotLoggedIn(message: "request server") }
        do {
            async let posters = client.givesPosters()
            let titles = try await client.search(text: text, language: InterfaceLanguage.current).filter { $0.status != .available }
            let gives = await posters
            if client === self.client { givesPosters = gives }
            return titles
        } catch {
            throw await explained(error, from: client)
        }
    }

    func request(_ title: RequestableTitle) async throws -> RequestStatus {
        guard let client, isSignedIn else { throw JellyfinError.NotLoggedIn(message: "request server") }
        do {
            return try await client.request(id: title.id, kind: title.kind)
        } catch {
            throw await explained(error, from: client)
        }
    }

    /// This server answers "forbidden" (403) both to an expired session and to what the account may not do: asked which.
    /// The address stays, to sign in again.
    private func explained(_ error: Error, from client: RequestClient) async -> Error {
        switch error as? JellyfinError {
        case .Unauthorized, .Forbidden: break
        default: return error
        }
        guard let isValid = try? await client.isSignedIn(), !isValid else { return error }
        if client === self.client, let profile, let address {
            logger.info("The session of the request server has expired")
            isSignedIn = false
            _ = Self.save(Saved(address: address, session: nil), for: profile)
        }
        return JellyfinError.NotLoggedIn(message: "request server")
    }
}

/// Texts of a title that can be asked for (pure functions, tested).
enum RequestText {
    static func status(_ status: RequestStatus) -> String? {
        switch status {
        case .none: nil
        case .pending: tr("Waiting for approval")
        case .processing: tr("On its way")
        case .partlyAvailable: tr("Partly in the library")
        case .available: tr("In the library")
        case .refused: tr("Refused")
        }
    }

    /// A series partly there can be asked for again: the server only adds what is missing.
    static func canRequest(_ title: RequestableTitle) -> Bool {
        title.status == .none || (title.kind == .tv && title.status == .partlyAvailable)
    }

    static func message(for error: Error) -> String {
        switch error as? JellyfinError {
        case .Unauthorized, .NotLoggedIn: tr("Your session on the request server has expired. Sign in again in Settings ▸ Profiles.")
        case .Forbidden: tr("The request server refuses it: your account may not ask for this title, or has reached its limit.")
        case .Network, .ServerUnreachable: tr("The request server does not answer.")
        default: tr("The request server has a problem.")
        }
    }
}
