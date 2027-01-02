import SwiftUI

/// Under the search field: at the left what the library has, by library; at the right, always there, what can be added to it.
/// Words and a line rather than capsules: the navigation bar just above holds the same names.
struct SearchScopeBar: View {
    let results: SearchResults
    let text: String
    let scope: SearchScope
    /// Nil without a request server.
    let toAdd: Int?
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var line

    var body: some View {
        HStack(spacing: 20) {
            if results.hasNothing {
                Text("Nothing in your library for “\(text)”")
                    .font(.system(size: 13.5)).foregroundStyle(Theme.Colors.textSecondary).lineLimit(1)
                Spacer(minLength: 0)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 26) {
                        if !results.sections.isEmpty { tab(tr("All (results)"), count: nil, for: .all) }
                        ForEach(results.sections) { section in
                            tab(section.title, count: SearchSection.count(section.items.count), for: .section(section.id))
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            if let toAdd { addButton(count: toAdd) }
        }
        .frame(height: 44)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.Colors.hairline).frame(height: 1).zIndex(-1) }
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .animation(Theme.Motion.standard, value: scope)
    }

    private func tab(_ title: String, count: String?, for tab: SearchScope) -> some View {
        let isSelected = scope == tab
        return Button { results.chosen = tab } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 14.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                if let count { Text(count).font(.system(size: 13.5)).monospacedDigit().foregroundStyle(Theme.Colors.textTertiary) }
            }
            .lineLimit(1)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if isSelected {
                    Capsule().fill(Theme.Colors.accent).frame(height: 2).matchedGeometryEffect(id: "line", in: line)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func addButton(count: Int) -> some View {
        let isSelected = scope == .toAdd
        return Button { results.chosen = .toAdd } label: {
            HStack(spacing: 7) {
                Image(systemName: "plus").font(.system(size: 11.5, weight: .bold))
                Text("To add").font(.system(size: 13.5, weight: .semibold))
                if results.isSearchingOutside {
                    ProgressView().controlSize(.mini).frame(width: 14)
                        // Seen on the filled button, too.
                        .environment(\.colorScheme, isSelected == (colorScheme == .dark) ? .light : .dark)
                } else if results.outsideProblem != nil {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.Colors.warning)
                } else {
                    Text(String(count)).font(.system(size: 13.5)).monospacedDigit().opacity(0.65)
                }
            }
            .foregroundStyle(isSelected ? Theme.Colors.accentForeground : Theme.Colors.textPrimary)
            .padding(.horizontal, 15)
            .frame(height: 32)
            .background(Capsule().fill(isSelected ? Theme.Colors.accent : Theme.Colors.surface))
            .overlay(Capsule().strokeBorder(Theme.Colors.glassBorder, lineWidth: isSelected ? 0 : 0.7))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .fixedSize()
        .help("Films and series that your library does not have")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
