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
        /// Another profile was opened meanwhile.
        case abandoned
    }

    private(set) var address: String?
    private(set) var isSignedIn = false
    @ObservationIgnored private var client: RequestClient?
    @ObservationIgnored private var profile: String?
    private let logger = Logger(subsystem: "com.playfin.app", category: "Requests")

    // MARK: File

    private static var file: URL { AppPaths.supportDirectory.appendingPathComponent("requests.json") }

    private static func read() -> [String: Saved] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Saved].self, from: data)) ?? [:]
    }

    private static func save(_ entry: Saved?, for profile: String) -> Bool {
        var all = read()
        all[profile] = entry
        guard let data = try? JSONEncoder().encode(all) else { return false }
        return SecretFile.write(data, to: file)
    }

    /// Addresses in use, whose headers must be kept (see `HeaderStore`).
    static var savedAddresses: [String] { read().values.map(\.address) }

    // MARK: Session

    func open(profile: String) {
        guard profile != self.profile else { return }
        close()
        self.profile = profile
        guard let saved = Self.read()[profile] else { return }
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
        let started: RequestSignIn
        do {
            started = try await candidate.beginSignIn()
            try await jellyfin.quickConnectApprove(code: started.code)
        } catch JellyfinError.Network(let message) {
            throw JellyfinError.Network(message: message)
        } catch {
            // Too old for the code, or Quick Connect is off on the Jellyfin server.
            return profile == self.profile ? .needsPassword : .abandoned
        }
        try await candidate.finishSignIn(secret: started.secret)
        return try keep(candidate, for: profile)
    }

    func connect(to address: String, username: String, password: String) async throws -> Outcome {
        let profile = profile
        let candidate = try RequestClient(address: address, session: nil)
        try await candidate.signInWithPassword(username: username, password: password)
        return try keep(candidate, for: profile)
    }

    private func keep(_ candidate: RequestClient, for profile: String?) throws -> Outcome {
        guard let profile, profile == self.profile else { return .abandoned }
        guard Self.save(Saved(address: candidate.address(), session: candidate.session()), for: profile) else {
            throw JellyfinError.Storage(message: "requests.json")
        }
        client = candidate
        address = candidate.address()
        isSignedIn = true
        return .signedIn
    }

    /// Ends the session, on the server too, and forgets the address.
    func disconnect() {
        guard let profile else { return }
        Self.forget(profile: profile)
        client = nil
        address = nil
        isSignedIn = false
    }

    /// Also for a profile that is not the open one.
    static func forget(profile: String) {
        guard let saved = read()[profile] else { return }
        _ = save(nil, for: profile)
        guard let client = try? RequestClient(address: saved.address, session: saved.session) else { return }
        Task { await client.signOut() }
    }

    // MARK: Requests

    /// Titles that the library does not have (entirely).
    func missingTitles(_ text: String) async throws -> [RequestableTitle] {
        guard let client, isSignedIn else { throw JellyfinError.NotLoggedIn(message: "request server") }
        do {
            return try await client.search(text: text, language: InterfaceLanguage.current).filter { $0.status != .available }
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
