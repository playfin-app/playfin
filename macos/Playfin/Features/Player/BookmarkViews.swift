import SwiftUI

/// Bookmarks of a book: a click goes to it, a right click renames or deletes it.
struct BookmarkList: View {
    @Environment(AppModel.self) private var model
    /// Files of the book, in order.
    let parts: [Movie]
    var onOpen: () -> Void = {}
    @State private var renamed: Bookmark?
    @State private var newName = ""

    var body: some View {
        VStack(spacing: 2) {
            ForEach(model.bookmarks.of(parts.map(\.id))) { bookmark in
                BookmarkRow(bookmark: bookmark, part: parts.count > 1 ? parts.first { $0.id == bookmark.itemId }?.displayTitle : nil) {
                    model.play(bookmark, of: parts)
                    onOpen()
                } onDelete: {
                    model.bookmarks.remove(bookmark.id)
                }
                .contextMenu {
                    Button("Rename…", systemImage: "pencil") {
                        newName = bookmark.name
                        renamed = bookmark
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { model.bookmarks.remove(bookmark.id) }
                }
            }
        }
        .alert("Name of the bookmark", isPresented: Binding(get: { renamed != nil }, set: { if !$0 { renamed = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") { if let renamed { model.bookmarks.rename(renamed.id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct BookmarkRow: View {
    let bookmark: Bookmark
    let part: String?
    let onOpen: () -> Void
    let onDelete: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    Image(systemName: isHovered ? "play.fill" : "bookmark.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bookmark.name)
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .lineLimit(1)
                        if let part, part != bookmark.name {
                            Text(part)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.Colors.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(formatPlayerTime(bookmark.seconds))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered ? 1 : 0)
            .help("Delete the bookmark")
            .accessibilityLabel("Delete the bookmark")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isHovered ? Theme.Colors.surfaceHover : .clear))
        .onHover { isHovered = $0 }
    }
}

/// Window of the player: a new bookmark, and those of the book.
struct BookmarksPopover: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void

    var body: some View {
        let parts = model.playedBookParts
        VStack(alignment: .leading, spacing: 8) {
            Text("Bookmarks")
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
            Button { model.addBookmark() } label: {
                Label("Add a bookmark here (B)", systemImage: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            if !model.bookmarks.of(parts.map(\.id)).isEmpty {
                ScrollView { BookmarkList(parts: parts, onOpen: close) }
                    .frame(maxHeight: 260)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .frame(width: 320)
    }
}
