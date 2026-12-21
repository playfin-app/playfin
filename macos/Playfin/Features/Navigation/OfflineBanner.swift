import SwiftUI

/// Discreet floating glass capsule shown below the navigation pill when the Jellyfin server is unreachable.
struct OfflineBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.Colors.warning)

            Text("Offline — showing saved content")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.Colors.textPrimary)

            Button {
                Task {
                    await model.retryConnection()
                }
            } label: {
                HStack(spacing: 5) {
                    if model.isRetryingConnection {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text("Retry")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Theme.Colors.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(Theme.Colors.surfaceHover))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(model.isRetryingConnection)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(
            CinemaGlassCapsule(
                borderOpacity: 0.18,
                shadowRadius: 12
            )
            .overlay(Capsule().strokeBorder(Theme.Colors.warning.opacity(0.35), lineWidth: 0.8))
        )
    }
}
