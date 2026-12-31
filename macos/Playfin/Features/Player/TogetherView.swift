import SwiftUI

/// Watching together: the groups of the server, or the one this Mac is in. In a window of the player, and in a sheet of
/// the library.
struct TogetherPanel: View {
    @Environment(AppModel.self) private var model
    /// Video being watched, to be shared with the group that is created.
    var video: (movie: Movie, seconds: () -> Double)?

    var body: some View {
        let together = model.together
        VStack(alignment: .leading, spacing: 14) {
            if let group = together.group {
                current(group)
            } else {
                Text("Watch together").font(.headline)
                Text("Everyone in the group sees the same video at the same time. Play, pause and jumps are shared.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                groups
                Button {
                    let sharing = video.map { (movie: $0.movie, seconds: $0.seconds()) }
                    Task { await together.create(name: newName, sharing: sharing) }
                } label: {
                    Label(video == nil ? "Start a group" : "Start a group with this video", systemImage: "plus")
                }
                .disabled(together.isBusy)
            }
            if let problem = together.problem ?? together.listProblem {
                Text(problem).font(.caption).foregroundStyle(Theme.Colors.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            // Groups come and go: read again while the window is open.
            while !Task.isCancelled {
                if together.group == nil, !together.isBusy { await together.refreshGroups() }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private var newName: String {
        model.activeProfile.map { tr("\($0.userName)'s group") } ?? tr("Playfin group")
    }

    @ViewBuilder
    private var groups: some View {
        let together = model.together
        if together.isBusy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Joining…").font(.callout)
            }
        } else if together.groups.isEmpty {
            Text("No group at the moment.").font(.callout).foregroundStyle(.secondary)
        } else {
            ForEach(together.groups, id: \.id) { group in
                HStack(spacing: 10) {
                    Image(systemName: "person.2.fill").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.name).lineLimit(1)
                        Text(group.participants.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("Join") { Task { await together.join(group) } }
                }
            }
        }
    }

    @ViewBuilder
    private func current(_ group: SyncGroup) -> some View {
        let together = model.together
        HStack(spacing: 10) {
            Image(systemName: "person.2.fill")
            Text(group.name).font(.headline).lineLimit(1)
            Spacer(minLength: 0)
        }
        Text(group.participants.joined(separator: ", "))
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if !together.isFollowing {
            Text("You closed the player: the group goes on without you.").font(.caption).foregroundStyle(.secondary)
            Button("Watch with the group again", systemImage: "play.fill") { Task { await together.followAgain() } }
        } else if together.isWaiting {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for everyone to be ready…").font(.caption).foregroundStyle(.secondary)
            }
        } else if !together.hasVideo {
            Text("Choose a film or an episode: it opens for everyone.").font(.caption).foregroundStyle(.secondary)
        }
        Button("Leave the group", systemImage: "rectangle.portrait.and.arrow.right") { together.leave() }
    }
}

/// From the library.
struct TogetherSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            TogetherPanel()
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}

/// Over the video, while someone is not ready.
struct WaitingForGroupBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.together.isActive, model.together.isWaiting {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Waiting for everyone to be ready…").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(CinemaGlassCapsule(borderOpacity: 0.28, shadowRadius: 12))
            .padding(.top, 76)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}
