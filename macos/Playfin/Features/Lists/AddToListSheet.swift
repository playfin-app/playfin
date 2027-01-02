import SwiftUI

/// "Add to a list…" of the right-click menus (absent for what no list takes, and offline).
struct AddToListMenuItem: View {
    @Environment(AppModel.self) private var model
    let movie: Movie

    var body: some View {
        if movie.canJoinList, !model.isServerUnreachable {
            Button("Add to a list…", systemImage: "text.badge.plus") { model.addToListRequest = .init(item: movie) }
        }
    }
}

/// "Add to" button of the detail pages, always there so that the other buttons do not move.
struct AddToListButton: View {
    @Environment(AppModel.self) private var model
    let item: Movie

    var body: some View {
        DetailCircleButton(systemName: "text.badge.plus", tint: .white, caption: tr("Add to"), help: tr("Add to a playlist or a collection")) {
            model.addToListRequest = .init(item: item)
        }
        .disabled(!item.canJoinList || model.isServerUnreachable)
    }
}

/// Window to choose the playlist (or the collection) that receives an item, or to create one.
struct AddToListSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: Movie

    @State private var kind = AppModel.ListKind.playlist
    @State private var lists: [Movie] = []
    @State private var isLoading = true
    @State private var action = OneTimeAction()
    @State private var newName = ""
    @State private var message: String?
    /// List that has just received the item: its tick shows for a moment before the window closes.
    @State private var addedTo: String?

    /// A collection holds films and series. Only for the accounts allowed to change them: they are common to everyone.
    private var offersCollections: Bool { model.listRights?.collections == true && (item.isMovie || item.isSeries) }
    private var trimmedName: String { newName.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Add to a list").font(.headline)
                Text(item.episodeSubtitle.map { "\(item.displayTitle) · \($0)" } ?? item.name)
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            if offersCollections {
                Picker("", selection: $kind) {
                    Text("Playlists").tag(AppModel.ListKind.playlist)
                    Text("Collections").tag(AppModel.ListKind.collection)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            listOfLists
            HStack {
                TextField(kind == .playlist ? "New playlist" : "New collection", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(create)
                Button("Create", action: create).disabled(trimmedName.isEmpty || action.isBusy)
            }
            if let message { Text(message).font(.caption).foregroundStyle(Theme.Colors.error) }
            HStack {
                Text(kind == .playlist ? "New playlists are private." : "Collections are visible to everyone on the server.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 400)
        .task { await model.loadListRights() }
        .task(id: kind) { await load() }
    }

    private var listOfLists: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(lists, id: \.id) { list in
                    Button { add(to: list) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: addedTo == list.id ? "checkmark.circle.fill" : (kind == .playlist ? "list.bullet" : "square.stack"))
                                .foregroundStyle(addedTo == list.id ? Theme.Colors.reachable : .secondary)
                                .frame(width: 20)
                            Text(list.name).lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(ListRowButtonStyle())
                    .disabled(action.isBusy)
                }
            }
        }
        .frame(height: 210)
        .overlay {
            if isLoading {
                ProgressView().controlSize(.small)
            } else if lists.isEmpty {
                Text(kind == .playlist ? "No playlist yet." : "No collection yet.").foregroundStyle(.secondary)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    private func load() async {
        isLoading = true
        lists = []
        message = nil
        let found = await model.lists(kind)
        guard !Task.isCancelled else { return }
        lists = found ?? []
        if found == nil { message = tr("The lists could not be read.") }
        isLoading = false
    }

    private func add(to list: Movie) {
        let kind = kind
        run(kind, addedTo: list.id) { client in
            switch kind {
            case .playlist: try await client.addToPlaylist(playlistId: list.id, itemIds: [item.id])
            case .collection: try await client.addToCollection(collectionId: list.id, itemIds: [item.id])
            }
        }
    }

    private func create() {
        guard !trimmedName.isEmpty else { return }
        let (kind, name) = (kind, trimmedName)
        run(kind, addedTo: nil) { client in
            switch kind {
            case .playlist: _ = try await client.createPlaylist(name: name, itemIds: [item.id])
            case .collection: _ = try await client.createCollection(name: name, itemIds: [item.id])
            }
        }
    }

    private func run(_ kind: AppModel.ListKind, addedTo id: String?, _ work: @escaping @MainActor (JellyfinClient) async throws -> Void) {
        action.run {
            message = nil
            message = await model.changeList(kind, work)
            guard message == nil else { return false }
            addedTo = id
            if id != nil { try? await Task.sleep(for: .milliseconds(450)) }
            dismiss()
            return true
        }
    }
}

/// An action to do once, even when its button is clicked twice: the second click would add the same item again. Ready
/// again only after a failure.
@MainActor
@Observable
final class OneTimeAction {
    private(set) var isBusy = false

    /// `work` returns false if it failed.
    func run(_ work: @escaping @MainActor () async -> Bool) {
        guard !isBusy else { return }
        isBusy = true
        Task { if await !work() { isBusy = false } }
    }
}

/// Row of the window: lit under the mouse.
private struct ListRowButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(configuration.isPressed ? 0.16 : (isHovered ? 0.09 : 0))))
            .onHover { isHovered = $0 }
    }
}

private struct FolderSymbolKey: EnvironmentKey {
    static let defaultValue = "film"
}

private struct RemoveFromCollectionKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (Movie) -> Void)? = nil
}

extension EnvironmentValues {
    /// Symbol of a card without a picture that does not say what it holds: a folder (an author, a book in several files).
    var folderSymbol: String {
        get { self[FolderSymbolKey.self] }
        set { self[FolderSymbolKey.self] = newValue }
    }

    /// Given by the page of a collection that the user may change: its cards then offer to take an item out of it.
    var removeFromCollection: (@MainActor @Sendable (Movie) -> Void)? {
        get { self[RemoveFromCollectionKey.self] }
        set { self[RemoveFromCollectionKey.self] = newValue }
    }
}
