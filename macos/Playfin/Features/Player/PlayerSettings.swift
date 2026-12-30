import Foundation

/// mpv options applied at the start of each playback: the core computes them from the saved settings.
enum PlayerOptions {
    /// Language codes ("fr", "en"…) of the system's preferred languages, to choose audio and subtitle tracks.
    static func systemLanguageCodes(_ identifiers: [String] = Locale.preferredLanguages) -> [String] {
        var codes: [String] = []
        for identifier in identifiers {
            let code = Locale(identifier: identifier).language.languageCode?.identifier ?? ""
            if !code.isEmpty, !codes.contains(code) { codes.append(code) }
        }
        return codes
    }

    static func current(settings: AppSettings? = nil) -> [MpvOption] {
        let values = settings ?? SettingsStore(dir: AppPaths.supportDirectory.path).load()
        return mpvOptions(settings: values, systemLanguages: systemLanguageCodes())
    }
}

/// Where to resume, and what counts as finished: the rule is in the core (`progress.rs`), shared with the reports
/// made offline. It depends on the type: an audiobook does not follow the percentages of a movie.
enum ResumeRule {
    static func startSeconds(positionTicks: Int64, runTimeTicks: Int64?, itemType: String?) -> Double {
        // Not started (most items of a grid): no need to ask the core.
        guard positionTicks > 0 else { return 0 }
        return Double(resumePositionTicks(positionTicks: positionTicks, runTimeTicks: runTimeTicks, itemType: itemType)) / ticksPerSecond
    }
}
