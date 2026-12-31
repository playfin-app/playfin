import SwiftUI

/// Settings ▸ Profiles: the request server of the open profile.
struct RequestsSection: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var needsPassword = false
    @State private var connecting: Task<Void, Never>?
    @State private var problem: String?

    var body: some View {
        Section {
            if model.requests.isSignedIn, let connected = model.requests.address {
                LabeledContent {
                    Button("Disconnect") { model.disconnectRequests() }
                } label: {
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.Colors.reachable)
                    Text(connected).foregroundStyle(.secondary)
                }
            } else {
                // Its session has expired, or it is gone for good.
                if let former = model.requests.address {
                    LabeledContent {
                        Button("Remove") { model.disconnectRequests() }
                    } label: {
                        Label("Your session has expired", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.Colors.warning)
                        Text(former).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    TextField("Address", text: $address, prompt: Text(verbatim: tr("https://requests.example.com or 192.0.2.10:5055")))
                        .labelsHidden()
                        .onSubmit(connect)
                    Button(isConnecting ? "Connecting…" : "Connect", action: connect)
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isConnecting || (needsPassword && username.isEmpty))
                }
                if needsPassword {
                    Text("This server needs the name and password of your Jellyfin account. They are sent once and not kept.")
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("Username", text: $username, prompt: Text("Username")).labelsHidden()
                    SecureField("Password", text: $password, prompt: Text("Password")).labelsHidden().onSubmit(connect)
                }
                if addressSendsTokenUnencrypted(url: address), !address.isEmpty {
                    Label("Remote address over http: the token would travel in clear text. Prefer https.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Theme.Colors.warning)
                }
                if !address.isEmpty { HeadersButton(address: address) }
                if let problem { Text(problem).font(.caption).foregroundStyle(Theme.Colors.error) }
            }
        } header: {
            Text("Requests (Seerr, Jellyseerr)")
        } footer: {
            Text("""
                Then the search also shows the films and series that your library does not have, and you can ask for them. Playfin \
                signs in there with the open profile: only give the address of a server you trust.
                """)
                .font(.caption).foregroundStyle(.secondary)
        }
        .textFieldStyle(.roundedBorder)
        .disabled(isConnecting)
        .onAppear { address = model.requests.address ?? "" }
        // Another profile has its own server.
        .onChange(of: model.activeProfileKey) { _, _ in
            stop()
            address = model.requests.address ?? ""
        }
        // The password was typed for the former address: never sent to another one.
        .onChange(of: address) { _, _ in stop() }
        .onDisappear { stop() }
    }

    private func stop() {
        connecting?.cancel()
        connecting = nil
        (needsPassword, username, password, problem) = (false, "", "", nil)
    }

    private var isConnecting: Bool { connecting != nil }

    private func connect() {
        guard let client = model.client, !isConnecting else { return }
        problem = nil
        let (address, usesPassword) = (address, needsPassword)
        connecting = Task {
            let result: Result<RequestsModel.Outcome, Error>
            do {
                result = .success(usesPassword
                    ? try await model.requests.connect(to: address, username: username, password: password)
                    : try await model.requests.connect(to: address, approvedBy: client))
            } catch {
                result = .failure(error)
            }
            if case .success(.jellyfinSessionExpired) = result { model.fail(JellyfinError.Unauthorized(message: ""), for: client) }
            guard !Task.isCancelled else { return }
            connecting = nil
            switch result {
            case .success(let outcome):
                needsPassword = outcome == .needsPassword
                if outcome == .signedIn { (username, password) = ("", "") }
            case .failure(JellyfinError.Unauthorized) where !usesPassword:
                problem = tr("The request server refuses the connection. If it is behind a gate, add its headers.")
            case .failure(let error):
                problem = Self.message(for: error)
            }
        }
    }

    private static func message(for error: Error) -> String {
        switch error as? JellyfinError {
        case .Unauthorized: tr("Wrong name or password.")
        case .Forbidden: tr("This account may not use the request server.")
        case .InvalidInput: tr("This address is not valid, or leads to another one.")
        case .Network, .ServerUnreachable: tr("Nothing answers at this address.")
        case .Storage: tr("The files of the app could not be read or written.")
        default: tr("There is no request server at this address.")
        }
    }
}
