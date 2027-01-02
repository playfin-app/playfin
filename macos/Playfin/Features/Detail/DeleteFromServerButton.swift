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

/// What to know before deleting (pure functions, tested).
enum DeletionText {
    static func warning(for item: Movie, isDownloaded: Bool) -> String {
        let what = item.isSeries
            ? tr("All its seasons and episodes are erased from the server, with their files, for everyone who uses it.")
            : tr("Its files are erased from the server, for everyone who uses it.")
        return ([what, tr("This cannot be undone.")] + (isDownloaded ? [tr("The copy downloaded on this Mac stays.")] : [])).joined(separator: " ")
    }
}
