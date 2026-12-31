import SwiftUI

/// List of keyboard shortcuts (Help ▸ Keyboard Shortcuts menu, ⇧⌘/).
struct ShortcutsHelpView: View {
    @Environment(\.dismiss) private var dismiss

    private let sections: [(title: String, items: [(keys: String, action: String)])] = [
        (tr("Navigation"), [
            ("⌘1", tr("Home")), ("⌘2", tr("Library")), ("⌘3", tr("Downloads")), ("⌘4", tr("Favourites")), ("⌘F", tr("Search")),
            ("⇧⌘A", tr("Add a server address")), ("⇧⌘G", tr("Watch together")), (tr("⌃⌘1 to ⌃⌘9"), tr("Switch profile")), ("⌘,", tr("Settings")),
            (tr("Space"), tr("Play the selected item")), (tr("Esc"), tr("Back"))
        ]),
        (tr("Player"), [
            (tr("Space"), tr("Play / pause")), ("← / →", tr("Skip back / forward (length set in Settings)")),
            ("↑ / ↓", tr("Volume")), ("M", tr("Mute")), ("C", tr("Subtitles on / off")), ("[ / ]", tr("Slower / faster")),
            ("P / N", tr("Previous / next episode")), ("⇧S / ⌥⇧S", tr("Take a picture, with / without subtitles")),
            ("B", tr("Bookmark in an audiobook")), ("F", tr("Full screen")), (tr("Esc"), tr("Leave full screen"))
        ])
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Keyboard shortcuts").font(.title2.bold())
            ForEach(sections, id: \.title) { section in
                VStack(alignment: .leading, spacing: 8) {
                    Text(section.title).font(.headline).foregroundStyle(.secondary)
                    ForEach(section.items, id: \.keys) { item in
                        HStack {
                            Text(item.keys)
                                .font(.system(.body, design: .monospaced))
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.Colors.surface))
                                .frame(minWidth: 130, alignment: .leading)
                            Text(item.action)
                            Spacer()
                        }
                    }
                }
            }
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(28)
        .frame(width: 520)
    }
}
