import SwiftUI

/// Settings ▸ Profiles: the request server of the open profile.
struct RequestsSection: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var needsPassword = false
    @State private var isConnecting = false
    @State private var problem: String?

    var body: some View {
        Section {
            if model.requests.isSignedIn, let connected = model.requests.address {
                LabeledContent {
                    Button("Disconnect") { model.requests.disconnect() }
                } label: {
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.Colors.reachable)
                    Text(connected).foregroundStyle(.secondary)
                }
            } else {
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
        .onAppear { address = model.requests.address ?? "" }
        // Another profile has its own server.
        .onChange(of: model.activeProfileKey) { _, _ in
            address = model.requests.address ?? ""
            (needsPassword, username, password, problem) = (false, "", "", nil)
        }
    }

    private func connect() {
        guard let client = model.client, !isConnecting else { return }
        isConnecting = true
        problem = nil
        Task {
            defer { isConnecting = false }
            do {
                let outcome = needsPassword
                    ? try await model.requests.connect(to: address, username: username, password: password)
                    : try await model.requests.connect(to: address, approvedBy: client)
                needsPassword = outcome == .needsPassword
                if outcome == .signedIn { (username, password) = ("", "") }
            } catch JellyfinError.Unauthorized {
                problem = tr("Wrong name or password.")
            } catch JellyfinError.Forbidden {
                problem = tr("This account may not use the request server.")
            } catch JellyfinError.InvalidInput {
                problem = tr("This address is not valid, or leads to another one.")
            } catch JellyfinError.Network {
                problem = tr("Nothing answers at this address.")
            } catch {
                problem = tr("There is no request server at this address.")
            }
        }
    }
}
