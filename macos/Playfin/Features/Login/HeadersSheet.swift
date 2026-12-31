import SwiftUI

/// Opens the headers of an address.
struct HeadersButton: View {
    let address: String
    @State private var isOpen = false

    var body: some View {
        Button("My server is behind a gate (Cloudflare Access…)") { isOpen = true }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.tint)
            .disabled(serverOrigin(address: address) == nil)
            .sheet(isPresented: $isOpen) { HeadersSheet(address: address) }
    }
}

/// Headers sent with every request to an address.
struct HeadersSheet: View {
    let address: String
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [Row]
    @State private var problem: String?

    struct Row: Identifiable, Equatable {
        let id = UUID()
        var name = ""
        var value = ""
        var isEmpty: Bool { (name + value).trimmingCharacters(in: .whitespaces).isEmpty }
    }

    init(address: String) {
        self.address = serverOrigin(address: address) ?? address
        let saved = HeaderStore.headers(of: address).map { Row(name: $0.name, value: $0.value) }
        _rows = State(initialValue: saved.isEmpty ? [Row()] : saved)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Headers of this server").font(.headline)
                Text(address).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text("""
                Sent with every request to this server, and to no other. They are kept like your sessions, in a file that only \
                your account on this Mac can read.
                """)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                ForEach($rows) { $row in
                    HStack {
                        TextField("Name", text: $row.name)
                        SecureField("Value", text: $row.value)
                        Button { rows.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Remove this header")
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            HStack {
                Button("Add a header", systemImage: "plus") { rows.append(Row()) }
                Button("Cloudflare Access") { addCloudflare() }
                    .help("Adds the two names of a Cloudflare service token")
            }
            .controlSize(.small)
            if let problem { Text(problem).font(.caption).foregroundStyle(Theme.Colors.error) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save", action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func addCloudflare() {
        rows.removeAll(where: \.isEmpty)
        for name in ["CF-Access-Client-Id", "CF-Access-Client-Secret"]
        where !rows.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            rows.append(Row(name: name))
        }
    }

    private func save() {
        var headers: [ServerHeader] = []
        for row in rows where !row.isEmpty {
            do {
                headers.append(try checkServerHeader(header: ServerHeader(name: row.name, value: row.value)))
            } catch {
                problem = row.name.isEmpty
                    ? tr("A header has no name.") : tr("\"\(row.name)\" cannot be sent: its name or its value is not valid, or the app fills it in itself.")
                return
            }
        }
        if HeaderStore.save(headers, for: address) { dismiss() } else { problem = tr("The headers could not be saved.") }
    }
}
