import Foundation
import Observation
import os

/// Request server (Seerr, Jellyseerr) of the open profile: to ask for a film or a series that the library does not have.
/// Its addresses are typed by the user; the account is not given to anyone else.
@MainActor
@Observable
final class RequestsModel {
    private struct Saved: Codable {
        let address: String
        /// Of the same server, for another network.
        let otherAddresses: [String]?
        /// Cookie of the session: gives access to the account, like a token.
        let session: String?
        /// Tells this server from the others. Missing in the files written before there could be two addresses.
        let serverKey: String?

        var addresses: [String] { [address] + (otherAddresses ?? []) }

        init?(_ client: RequestClient, session: String?) {
            let addresses = client.addresses()
            guard let first = addresses.first else { return nil }
            address = first
            otherAddresses = addresses.count > 1 ? Array(addresses.dropFirst()) : nil
            self.session = session
            serverKey = client.serverKey()
        }

        func client() -> RequestClient? { try? RequestClient(addresses: addresses, session: session, serverKey: serverKey) }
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

    enum Addition: Equatable {
        case added
        /// Nothing answers from here: kept, and checked before it is used.
        case addedWithoutAnswer
        /// Something else is there.
        case refused
        case abandoned
    }

    /// The best one first: at home, the local one.
    private(set) var addresses: [String] = []
    var address: String? { addresses.first }
    private(set) var isSignedIn = false
    /// What was asked for since the profile was opened, as last said by the server: the lists already on screen hold a former
    /// state. `request`: its number, to tell the answers that came before it.
    private var requested: [String: (title: RequestableTitle, request: Int)] = [:]
    @ObservationIgnored private var requestCount = 0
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

    // MARK: Session

    func open(profile: String) {
        guard profile != self.profile else { return }
        close()
        self.profile = profile
        guard let saved = (try? Self.read())?[profile] else { return }
        client = saved.client()
        addresses = client?.addresses() ?? saved.addresses
        isSignedIn = client != nil && saved.session != nil
    }

    func close() {
        profile = nil
        addresses = []
        client = nil
        isSignedIn = false
        requested = [:]
    }

    /// Signs in with the Jellyfin account, without its password: the request server gives a code, that `jellyfin` approves.
    func connect(to address: String, approvedBy jellyfin: JellyfinClient) async throws -> Outcome {
        let profile = profile
        let candidate = try await candidate(for: address)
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
        let candidate = try await candidate(for: address)
        guard isWanted(by: profile) else { return .abandoned }
        try await candidate.signInWithPassword(username: username, password: password)
        return try await keep(candidate, for: profile)
    }

    /// Client to sign in with. After an expired session, any address of the server will do: the one that answers from here.
    private func candidate(for typed: String) async throws -> RequestClient {
        let alone = try RequestClient(addresses: [typed], session: nil, serverKey: nil)
        guard let key = client?.serverKey() else {
            try await alone.check()
            return alone
        }
        let all = try RequestClient(addresses: addresses + [typed], session: nil, serverKey: key)
        if addresses.contains(alone.addresses()[0]), (try? await all.check()) != nil { return all }
        try await alone.check()
        // Another address of the same server, or another server.
        return alone.serverKey() == key ? all : alone
    }

    private func keep(_ candidate: RequestClient, for profile: String?) async throws -> Outcome {
        guard let profile, isWanted(by: profile) else {
            await candidate.signOut() // a session that nobody would ever close
            return .abandoned
        }
        guard Self.save(Saved(candidate, session: candidate.session()), for: profile) else {
            await candidate.signOut()
            throw JellyfinError.Storage(message: "requests.json")
        }
        client = candidate
        requested = [:] // perhaps another server
        addresses = candidate.addresses()
        isSignedIn = true
        return .signedIn
    }

    // MARK: Addresses

    /// Another address of the same server, to reach it at home as well as away.
    func addAddress(_ typed: String) async throws -> Addition {
        guard let client, let profile else { return .abandoned }
        let owner = try await client.ownerOf(address: typed)
        // Another server, or another list of addresses, meanwhile.
        guard isWanted(by: profile), client === self.client else { return .abandoned }
        guard owner != .somethingElse else { return .refused }
        try use(client.addresses() + [typed], of: client, for: profile)
        return owner == .sameServer ? .added : .addedWithoutAnswer
    }

    /// The last one goes away with the session (see `disconnect`).
    func removeAddress(_ address: String) throws {
        guard let client, let profile, addresses.count > 1 else { return }
        try use(addresses.filter { $0 != address }, of: client, for: profile)
    }

    private func use(_ addresses: [String], of former: RequestClient, for profile: String) throws {
        let client = try RequestClient(addresses: addresses, session: former.session(), serverKey: former.serverKey())
        guard Self.save(Saved(client, session: client.session()), for: profile) else { throw JellyfinError.Storage(message: "requests.json") }
        self.client = client
        self.addresses = client.addresses()
    }

    /// The local address may now be that of something else: checked again before the next question.
    func networkChanged() { client?.networkChanged() }

    /// Forgets the server. Returns the client to sign out with.
    func disconnect() -> RequestClient? {
        guard let profile else { return nil }
        let client = Self.forget(profile: profile)
        self.client = nil
        addresses = []
        isSignedIn = false
        requested = [:]
        return client
    }

    /// Also for a profile that is not the open one.
    static func forget(profile: String) -> RequestClient? {
        guard let saved = (try? read())?[profile] else { return nil }
        _ = save(nil, for: profile)
        return saved.client()
    }

    // MARK: Requests

    /// Films and series with this name, those of the library too, in the order of the site of this server.
    func search(_ text: String) async throws -> [RequestableTitle] {
        guard let client, isSignedIn else { throw JellyfinError.NotLoggedIn(message: "request server") }
        let hadKey = client.serverKey() != nil
        let before = requestCount
        do {
            let found = try await client.search(text: text, language: InterfaceLanguage.current)
            learn(found, askedAfter: before, from: client)
            // Signed in before the key was kept.
            if !hadKey, client.serverKey() != nil, client === self.client, let profile {
                _ = Self.save(Saved(client, session: client.session()), for: profile)
            }
            return found
        } catch {
            throw await explained(error, from: client)
        }
    }

    /// What it takes to recognise a title before asking for it.
    func details(id: Int64, kind: RequestKind) async throws -> RequestableDetails {
        guard let client, isSignedIn else { throw JellyfinError.NotLoggedIn(message: "request server") }
        let before = requestCount
        do {
            let found = try await client.details(id: id, kind: kind, language: InterfaceLanguage.current)
            learn([found.title] + found.similar, askedAfter: before, from: client)
            return found
        } catch {
            throw await explained(error, from: client)
        }
    }

    /// A newer answer about what was asked for: accepted, arrived, refused… `askedAfter`: the requests already made then.
    private func learn(_ titles: [RequestableTitle], askedAfter count: Int, from client: RequestClient) {
        guard client === self.client else { return }
        for title in titles {
            guard let known = requested[title.key], known.request <= count, known.title != title else { continue }
            requested[title.key] = (title, known.request)
        }
    }

    /// As it stands now.
    func current(_ title: RequestableTitle) -> RequestableTitle {
        guard let known = requested[title.key]?.title else { return title }
        var title = title
        (title.status, title.libraryId) = (known.status, known.libraryId)
        return title
    }

    func request(_ title: RequestableTitle) async throws {
        guard let client, isSignedIn else { throw JellyfinError.NotLoggedIn(message: "request server") }
        do {
            var asked = title
            asked.status = try await client.request(id: title.id, kind: title.kind)
            // Another server, or another profile, meanwhile.
            guard client === self.client else { return }
            requestCount += 1
            requested[title.key] = (asked, requestCount)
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
        if client === self.client, let profile {
            logger.info("The session of the request server has expired")
            isSignedIn = false
            _ = Self.save(Saved(client, session: nil), for: profile)
        }
        return JellyfinError.NotLoggedIn(message: "request server")
    }
}

extension RequestableTitle {
    /// A film and a series can have the same number.
    var key: String { "\(kind)-\(id)" }

    /// Its page in the library, even if some seasons are missing there.
    var libraryPage: String? { status == .available || status == .partlyAvailable ? libraryId : nil }

    /// Its page: the one of the library once it is there, otherwise its presentation.
    var route: Route { libraryPage.map(Route.movie) ?? .requestable(id: id, kind: kind, name: title) }
}

/// Texts of a title that can be asked for (pure functions, tested).
enum RequestText {
    static func kind(_ kind: RequestKind) -> String { kind == .movie ? tr("Film") : tr("Series (one)") }

    static func ask(for kind: RequestKind) -> String { kind == .movie ? tr("Request") : tr("Request every season") }

    /// "Film · 1979 · 1 hr 57 min · Horror".
    static func summary(of details: RequestableDetails) -> [String] {
        let length = details.title.kind == .tv ? nil : details.minutes.flatMap { Movie.durationText(minutes: Int($0)) }
        let seasons = details.seasons.map { $0 > 1 ? tr("\(Int($0)) Seasons") : tr("1 Season") }
        return ([kind(details.title.kind), details.title.year.map(String.init), length, seasons] + details.genres.prefix(2).map { $0 }).compactMap { $0 }
    }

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
