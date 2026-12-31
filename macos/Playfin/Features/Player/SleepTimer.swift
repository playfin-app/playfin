import Foundation
import Observation
import SwiftUI

/// Pauses the playback later: after some time, or at the end of what is playing. Shared by the video and the music
/// players, and kept from one episode to the next.
@MainActor
@Observable
final class SleepTimer {
    enum Choice: Hashable {
        case off, minutes(Int)
        /// End of the video or of the song; of the chapter in an audiobook that has some.
        case end
    }

    static let durations = [15, 30, 45, 60]

    private(set) var choice: Choice = .off
    /// When it stops (nil: at the end of something).
    private(set) var endsAt: Date?
    /// Pauses what is playing, the sound going down during these seconds.
    @ObservationIgnored var onEnd: ((_ fade: Double) -> Void)?
    /// Set again, or switched off, by someone who is there.
    @ObservationIgnored var onStart: (() -> Void)?
    @ObservationIgnored private var countdown: Task<Void, Never>?
    /// Chapter being listened to, and the last position seen.
    @ObservationIgnored private var chapter: Int?
    @ObservationIgnored private var lastPosition: Double?

    func start(_ choice: Choice) {
        cancel()
        onStart?()
        self.choice = choice
        guard case .minutes(let minutes) = choice else { return }
        run(for: .seconds(minutes * 60), endsAt: Date().addingTimeInterval(Double(minutes) * 60))
    }

    func cancel() {
        countdown?.cancel()
        countdown = nil
        choice = .off
        endsAt = nil
        chapter = nil
        lastPosition = nil
    }

    /// Not private: the tests do not wait for minutes.
    func run(for duration: Duration, endsAt date: Date) {
        endsAt = date
        countdown = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.finish(fade: 10)
        }
    }

    private func finish(fade: Double) {
        cancel()
        onEnd?(fade)
    }

    /// End of a video, a song or a part. True: this was the last one, nothing follows it.
    func itemFinished() -> Bool {
        guard choice == .end else { return false }
        cancel()
        return true
    }

    /// Another book, or another part of it: its chapters have nothing to do with the former ones.
    func itemChanged() {
        chapter = nil
        lastPosition = nil
    }

    /// Follows the position to stop at the end of a chapter. Going to another chapter oneself is not its end.
    /// `index`: nil for what has no chapters to stop at (a video, a song).
    func positionChanged(to position: Double, chapter index: Int?) {
        guard choice == .end else { return }
        defer { lastPosition = position }
        guard let index, let lastPosition, let chapter else {
            chapter = index
            return
        }
        guard index != chapter else { return }
        self.chapter = index
        // Almost at once: these are already the first words of the next one.
        if index == chapter + 1, (0...4).contains(position - lastPosition) { finish(fade: 0.5) }
    }

    /// "12 min", "End", nil when it is off.
    func remaining(at date: Date = Date()) -> String? {
        switch choice {
        case .off: nil
        case .end: tr("End")
        case .minutes: endsAt.map { tr("\(max(1, Int(($0.timeIntervalSince(date) / 60).rounded(.up)))) min") }
        }
    }
}

/// Asks whether someone is still watching, after several videos that started by themselves.
enum StillWatching {
    /// `limit` 0: never.
    static func mustAsk(startedAlone: Int, limit: UInt32) -> Bool {
        limit > 0 && startedAlone >= Int(limit)
    }

    /// A mouse that has really moved: its place is also given when the picture changes under it.
    static func hasMoved(from old: CGPoint?, to new: CGPoint) -> Bool {
        guard let old else { return false }
        return abs(old.x - new.x) + abs(old.y - new.y) > 3
    }
}

/// Follows the position for the end of a chapter. Its own small view: only it is redrawn when the position moves.
struct SleepTimerSync: View {
    let controller: PlayerController
    let timer: SleepTimer
    let itemId: String
    let isBook: Bool

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: timer.choice == .end && isBook ? controller.currentTime : 0) { _, position in
                timer.positionChanged(to: position, chapter: controller.chapters.count > 1 ? controller.currentChapterIndex : nil)
            }
            .onChange(of: itemId) { _, _ in timer.itemChanged() }
    }
}

/// "Sleep timer" part of the options.
struct SleepTimerSection: View {
    let timer: SleepTimer
    let movie: Movie
    let hasChapters: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sleep timer")
                .font(.headline)
                .foregroundStyle(.white)
            PopoverSegmentedBar(options: options, selection: timer.choice) { timer.start($0) }
            if let explanation {
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var options: [(label: String, value: SleepTimer.Choice)] {
        [(tr("Off (timer)"), .off)] + SleepTimer.durations.map { ("\($0) min", .minutes($0)) } + [(tr("End"), .end)]
    }

    /// What "End" means here.
    private var endExplanation: String {
        if hasChapters { return tr("Pauses at the end of this chapter.") }
        if movie.itemType == "Episode" { return tr("Pauses at the end of this episode.") }
        if movie.isMusicTrack { return tr("Pauses at the end of this song.") }
        return movie.isAudio ? tr("Pauses at the end of this part.") : tr("Pauses at the end of this video.")
    }

    private var explanation: String? {
        switch timer.choice {
        case .off: nil
        case .end: endExplanation
        case .minutes: timer.endsAt.map { tr("Pauses at \($0.formatted(date: .omitted, time: .shortened)), the sound going down slowly.") }
        }
    }
}

/// Small moon with the time left, in the player bar. A click opens the options.
struct SleepTimerBadge: View {
    let timer: SleepTimer

    var body: some View {
        if timer.choice != .off {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                Label(timer.remaining(at: context.date) ?? "", systemImage: "moon.zzz.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.16))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7))
                    )
            }
            .help("Sleep timer")
        }
    }
}

/// "Are you still watching?", over the last picture of the video.
struct StillWatchingCard: View {
    let next: Movie
    let onContinue: () -> Void
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Text("Are you still watching?")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.white)
            Text([next.displayTitle, next.episodeSubtitle].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button(action: onContinue) {
                    Label("Continue", systemImage: "play.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(.white))
                }
                .buttonStyle(PressableButtonStyle())
                Button(action: onStop) {
                    Text("Stop")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(GlassCapsule())
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
        .padding(28)
        .frame(maxWidth: 440)
        .background(GlassPanel(cornerRadius: Theme.Radius.panel))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.55))
    }
}
