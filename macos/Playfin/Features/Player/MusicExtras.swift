import SwiftUI

/// Lyrics of the song being played. When they have times, the line being sung is lit, and a click on a line goes to it.
struct LyricsView: View {
    @Environment(AppModel.self) private var model
    let song: Movie
    let controller: PlayerController

    private enum Content: Equatable { case loading, unavailable, lines([LyricLine]) }
    @State private var content = Content.loading

    var body: some View {
        Group {
            switch content {
            case .loading:
                ProgressView().controlSize(.large)
            case .unavailable:
                message(tr("The lyrics could not be read."))
            case .lines(let lines) where lines.isEmpty:
                message(tr("No lyrics for this song."))
            case .lines(let lines):
                LyricLines(lines: lines, current: currentLyric(lines: lines, seconds: controller.displayedTime).map(Int.init)) {
                    controller.seek(absolute: $0)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: song.id) {
            content = .loading
            let lines = await model.lyrics(of: song)
            guard !Task.isCancelled else { return }
            content = lines.map(Content.lines) ?? .unavailable
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.title3).foregroundStyle(.white.opacity(0.62))
    }
}

struct LyricLines: View {
    let lines: [LyricLine]
    let current: Int?
    let onSelect: (Double) -> Void

    /// Without times, every line is as readable as the others.
    private var follows: Bool { lines.contains { $0.startSeconds != nil } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        lineView(line, isCurrent: index == current).id(index)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 180)
            }
            .mask(LinearGradient(
                stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.16),
                        .init(color: .black, location: 0.78), .init(color: .clear, location: 0.95)],
                startPoint: .top, endPoint: .bottom
            ))
            .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
            .onChange(of: current) { _, current in
                guard let current else { return }
                withAnimation(Theme.Motion.page) { proxy.scrollTo(current, anchor: .center) }
            }
        }
    }

    @ViewBuilder
    private func lineView(_ line: LyricLine, isCurrent: Bool) -> some View {
        // An empty line is a silence.
        let text = Text(line.text.isEmpty ? "♪" : line.text)
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(.white.opacity(isCurrent || !follows ? 1 : 0.38))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .animation(Theme.Motion.hover, value: isCurrent)
        if let start = line.startSeconds {
            Button { onSelect(start) } label: { text.contentShape(Rectangle()) }.buttonStyle(.plain)
        } else {
            text.textSelection(.enabled)
        }
    }
}

/// Repeat, same volume and mix, under the queue.
struct MusicOptions: View {
    @Environment(AppModel.self) private var model
    let song: Movie

    var body: some View {
        @Bindable var settings = model.settings
        VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(Theme.Colors.hairline)
            Text("Repeat")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
            PopoverSegmentedBar(
                options: MusicRepeat.allCases.map { ($0.label, $0) },
                selection: model.musicRepeat,
                onSelect: { model.musicRepeat = $0 }
            )
            Toggle(isOn: $settings.values.sameVolume) {
                Text("Same volume for every song")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("Uses the volume that the server measured. A song that it did not measure stays as it is.")
            Button { model.playInstantMix(from: song) } label: {
                Label("Mix from this song", systemImage: "wand.and.stars")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isServerUnreachable)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
    }
}

/// "Mix" of the right-click menus.
struct InstantMixMenuItem: View {
    @Environment(AppModel.self) private var model
    let item: Movie

    var body: some View {
        if item.canStartMix, !model.isServerUnreachable {
            Button("Start a mix", systemImage: "wand.and.stars") { model.playInstantMix(from: item) }
        }
    }
}
