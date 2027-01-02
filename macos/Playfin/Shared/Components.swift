import SwiftUI

/// Style of clickable cards (posters, thumbnails, episodes): slight press-down on click. Hover is drawn by
/// the card itself, on the image only (see `PosterCard`).
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.Motion.hover, value: configuration.isPressed)
            .focusEffectDisabled()
    }
}

/// Shared visual feedback for buttons (capsules, circles): slight press-down on click, subtle brightening on hover.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> PressableLabel {
        PressableLabel(configuration: configuration)
    }

    struct PressableLabel: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .brightness(isHovered ? 0.06 : 0)
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .animation(Theme.Motion.hover, value: configuration.isPressed)
                .animation(Theme.Motion.hover, value: isHovered)
                .onHover { isHovered = $0 }
                .focusEffectDisabled()
        }
    }
}

extension View {
    /// Says what a button is for, just under it, when the pointer stays on it. For the buttons that are only an icon.
    /// `edge`: side towards which it goes on. To the left at first, since most of these buttons are at the right of the window.
    func hoverHint(_ text: String, towards edge: HorizontalEdge = .leading) -> some View { modifier(HoverHint(text: text, edge: edge)) }
}

/// Easier to notice than the help tags of the system. Not at once: moving across the buttons must not make them flash.
struct HoverHint: ViewModifier {
    let text: String
    var edge = HorizontalEdge.leading
    @State var isShown = false
    @State private var waiting: Task<Void, Never>?
    @Environment(\.isPageVisible) private var isPageVisible

    private func hide() {
        waiting?.cancel()
        isShown = false
    }

    func body(content: Content) -> some View {
        content
            .onHover { isInside in
                waiting?.cancel()
                guard isInside else {
                    isShown = false
                    return
                }
                waiting = Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    if !Task.isCancelled { isShown = true }
                }
            }
            .onDisappear(perform: hide)
            // A click opened another page over this one: the pointer never leaves the button.
            .onChange(of: isPageVisible) { _, isVisible in if !isVisible { hide() } }
            .overlay(alignment: edge == .leading ? .bottomTrailing : .bottomLeading) {
                if isShown { HoverHintLabel(text: text).offset(y: 34).transition(.opacity) }
            }
            .animation(Theme.Motion.hover, value: isShown)
            .accessibilityHint(text)
    }
}

struct HoverHintLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(white: 0.16)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.16), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Luminous top-lit Liquid Glass capsule surface used across navigation pills, filter pills and floating controls.
struct CinemaGlassCapsule: View {
    @Environment(\.colorScheme) private var colorScheme
    var tint: Color?
    var borderOpacity: Double = 0.28
    var shadowRadius: CGFloat = 18

    private var isLight: Bool { colorScheme == .light }

    var body: some View {
        let topFill = isLight ? Color.white.opacity(0.74) : (tint ?? Color.white.opacity(0.08)).opacity(1.25)
        let bottomFill = isLight ? Color.white.opacity(0.46) : Color.black.opacity(0.28)
        let topBorder = isLight ? Color.black.opacity(min(0.16, borderOpacity * 0.6)) : Color.white.opacity(borderOpacity)
        let bottomBorder = isLight ? Color.black.opacity(min(0.10, borderOpacity * 0.35)) : Color.white.opacity(borderOpacity * 0.35)

        Capsule()
            .fill(isLight ? .regularMaterial : .ultraThinMaterial)
            .overlay(
                Capsule().fill(
                    LinearGradient(colors: [topFill, bottomFill], startPoint: .top, endPoint: .bottom)
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    LinearGradient(colors: [topBorder, bottomBorder], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.9
                )
            )
            .shadow(color: .black.opacity(isLight ? 0.12 : 0.38), radius: shadowRadius, y: isLight ? 4 : 6)
    }
}

/// Luminous top-lit Liquid Glass circle surface used for floating icon buttons (back, profile, info, detail actions).
struct CinemaGlassCircle: View {
    @Environment(\.colorScheme) private var colorScheme
    var tint: Color?
    var borderOpacity: Double = 0.30
    var shadowRadius: CGFloat = 10

    private var isLight: Bool { colorScheme == .light }

    var body: some View {
        let topFill = isLight ? Color.white.opacity(0.74) : (tint ?? Color.white.opacity(0.10)).opacity(1.2)
        let bottomFill = isLight ? Color.white.opacity(0.46) : Color.black.opacity(0.26)
        let topBorder = isLight ? Color.black.opacity(min(0.16, borderOpacity * 0.55)) : Color.white.opacity(borderOpacity)
        let bottomBorder = isLight ? Color.black.opacity(min(0.10, borderOpacity * 0.32)) : Color.white.opacity(borderOpacity * 0.32)

        Circle()
            .fill(isLight ? .regularMaterial : .ultraThinMaterial)
            .overlay(
                Circle().fill(
                    LinearGradient(colors: [topFill, bottomFill], startPoint: .top, endPoint: .bottom)
                )
            )
            .overlay(
                Circle().strokeBorder(
                    LinearGradient(colors: [topBorder, bottomBorder], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.9
                )
            )
            .shadow(color: .black.opacity(isLight ? 0.10 : 0.34), radius: shadowRadius, y: isLight ? 3 : 4)
    }
}

/// Subtle radial ambient wash at the top of browse pages so floating glass controls have gentle depth.
struct CinemaAmbientTopWash: View {
    @Environment(\.colorScheme) private var colorScheme
    /// Colour of the light, otherwise white (and nothing in the light appearance).
    var tint: Color?

    var body: some View {
        if let tint {
            RadialGradient(
                colors: [tint.opacity(colorScheme == .dark ? 0.24 : 0.2), tint.opacity(0.08), .clear],
                center: UnitPoint(x: 0.5, y: 0.0), startRadius: 20, endRadius: 460 // its height: it is not cut
            )
            .frame(height: 460)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        } else if colorScheme == .dark {
            RadialGradient(
                colors: [Color.white.opacity(0.065), Color.white.opacity(0.02), .clear],
                center: UnitPoint(x: 0.5, y: 0.0),
                startRadius: 20,
                endRadius: 520
            )
            .frame(height: 360)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }
}

/// The app's primary play button: high-contrast monochrome capsule adapting cleanly to Dark and Light modes.
struct PlayButton: View {
    @Environment(AppModel.self) private var model
    let title: String
    var systemImage = "play.fill"
    var isProminent = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: systemImage).font(.system(size: 13.5, weight: .bold))
                Text(title).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(isProminent ? Theme.Colors.accentForeground : Theme.Colors.textPrimary)
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            .background {
                if isProminent {
                    Capsule()
                        .fill(Theme.Colors.accent.opacity(model.isServerUnreachable ? 0.55 : 0.98))
                        .shadow(color: .black.opacity(0.24), radius: 12, y: 4)
                } else {
                    CinemaGlassCapsule()
                }
            }
        }
        .buttonStyle(PressableButtonStyle())
        .help(model.isServerUnreachable ? tr("Server unreachable — streaming requires a connection") : title)
        .accessibilityLabel(title)
    }
}

/// Discreet circular white play button shown in the bottom-right corner of a hovered poster or thumbnail.
struct PlayOverlayButton: View {
    @Environment(AppModel.self) private var model
    let item: Movie
    var size: CGFloat = 32

    var body: some View {
        Button {
            model.play(item, fromStart: false)
        } label: {
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(.black)
                .offset(x: 1)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white.opacity(0.96)))
                .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        }
        .buttonStyle(PressableButtonStyle())
        .help(model.isServerUnreachable ? tr("Server unreachable — streaming requires a connection")
              : (item.resumeSeconds > 0 ? tr("Resume playback") : item.playHelp))
        .accessibilityLabel(item.resumeSeconds > 0 ? "Resume \(item.name)" : "Play \(item.name)")
    }
}

/// Minimal monochrome "downloaded" badge shown on posters and thumbnails.
struct DownloadedBadge: View {
    @Environment(AppModel.self) private var model
    let itemId: String

    var body: some View {
        if model.downloads.downloadedIds.contains(itemId) {
            Image(systemName: "arrow.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(
                    Circle()
                        .fill(Color.black.opacity(0.62))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))
                )
                .help("Downloaded: available offline")
                .accessibilityLabel("Downloaded")
        }
    }
}

/// Flow layout: elements side by side, wrapping to a new line when the width is full (genres, seasons).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 800
        var height: CGFloat = 0
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > width && currentX > 0 {
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        height = currentY + rowHeight
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > bounds.maxX && currentX > bounds.minX {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: .unspecified)
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Number of a row (song, chapter…), always on one line: in a column too narrow, "100" put its last digit under the others.
struct RowNumber: View {
    private let number: Int
    private let size: CGFloat

    init(_ number: Int, size: CGFloat = 12) {
        self.number = number
        self.size = size
    }

    var body: some View {
        // Verbatim: otherwise "1,000".
        Text(verbatim: String(number)).font(.system(size: size, design: .monospaced)).lineLimit(1).fixedSize()
    }

    /// Column wide enough for every number up to `last`, so that the titles stay under one another.
    static func width(upTo last: Int, size: CGFloat = 12, atLeast minimum: CGFloat) -> CGFloat {
        let digit = ("0" as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular)]).width
        return max(minimum, (digit * CGFloat(String(last).count)).rounded(.up))
    }
}
