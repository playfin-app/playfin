import SwiftUI

/// Deletes the title of a page from the server, once confirmed. Shown only to an account that may do it (`AppModel.canDelete`).
struct DeleteFromServerButton: View {
    @Environment(AppModel.self) private var model
    let item: Movie
    @State private var isConfirming = false
    @State private var isDeleting = false

    var body: some View {
        DetailCircleButton(systemName: "trash", tint: .white, caption: tr("Delete"), help: tr("Delete from the server…")) { isConfirming = true }
            .disabled(isDeleting || model.isServerUnreachable)
            .confirmationDialog("Delete “\(name)” from the server?", isPresented: $isConfirming) {
                Button("Delete from the server", role: .destructive, action: delete)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(DeletionText.warning(for: item, isDownloaded: model.downloads.downloadedIds.contains(item.id)))
            }
    }

    /// The name of an episode alone does not tell what would go away.
    private var name: String { [item.itemType == "Episode" ? item.seriesName : nil, item.name].compactMap { $0 }.joined(separator: " – ") }

    private func delete() {
        isDeleting = true
        Task {
            if let failure = await model.deleteFromServer(item) { model.offlineAlertMessage = failure }
            isDeleting = false
        }
    }
}

private struct DeletionRight: ViewModifier {
    @Environment(AppModel.self) private var model
    let id: String
    @Binding var isAllowed: Bool

    /// Opened without the server: asked once it is back.
    private struct Question: Equatable {
        let id: String
        let isOffline: Bool
    }

    func body(content: Content) -> some View {
        content.task(id: Question(id: id, isOffline: model.isServerUnreachable)) {
            guard !model.isServerUnreachable else { return }
            let answer = await model.canDelete(id)
            if !Task.isCancelled { isAllowed = answer }
        }
    }
}

extension View {
    /// Says whether the account may delete this title. For the whole page: a view that shows nothing yet asks nothing.
    func deletionRight(of id: String, _ isAllowed: Binding<Bool>) -> some View { modifier(DeletionRight(id: id, isAllowed: isAllowed)) }
}

/// What to know before deleting (pure functions, tested).
enum DeletionText {
    static func warning(for item: Movie, isDownloaded: Bool) -> String {
        let what = item.isSeries
            ? tr("All its seasons and episodes are erased from the server, with their files, for everyone who uses it.")
            : tr("Its files are erased from the server, for everyone who uses it.")
        return ([what, tr("This cannot be undone.")] + (isDownloaded ? [tr("The copy downloaded on this Mac stays.")] : [])).joined(separator: " ")
    }
}
