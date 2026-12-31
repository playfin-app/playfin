import Foundation

/// Text of the interface in its language, for what is not given directly to a `Text` or a `Button` (they translate by
/// themselves). The English text is the key: the translations are in `Localizable.xcstrings`.
func tr(_ text: String.LocalizationValue) -> String { String(localized: text) }

/// Language of the interface: the one of the Mac when the app has it, unless another one was chosen in the settings.
enum InterfaceLanguage: String, CaseIterable, Identifiable {
    case system = "", english = "en", french = "fr"

    var id: String { rawValue }

    /// Each language in its own words.
    var label: String {
        switch self {
        case .system: tr("Language of the Mac")
        case .english: "English"
        case .french: "Français"
        }
    }

    /// The one in use since the app was opened.
    static var current: String { Bundle.main.preferredLocalizations.first ?? "en" }

    /// macOS reads this preference of the app before anything else, at launch.
    private static let key = "AppleLanguages"

    static func chosen(in defaults: UserDefaults = AppPaths.defaults, domain: String = Bundle.main.bundleIdentifier ?? "") -> InterfaceLanguage {
        // Only the app's own preference: read normally, it would be the list of the Mac.
        let own = (defaults.persistentDomain(forName: domain)?[key] as? [String])?.first ?? ""
        return InterfaceLanguage(rawValue: String(own.prefix(2))) ?? .system
    }

    func save(in defaults: UserDefaults = AppPaths.defaults) {
        if self == .system { defaults.removeObject(forKey: Self.key) } else { defaults.set([rawValue], forKey: Self.key) }
    }
}

extension ServerAddress {
    /// The names given by the app are saved in English: shown in the language of the interface. The user's stay as they are.
    var shownLabel: String {
        switch label {
        case "Home": tr("Home (address)")
        case "Remote": tr("Remote")
        case "Office": tr("Office")
        default: label
        }
    }
}
