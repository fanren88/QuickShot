import Foundation

enum AppLanguage: String, CaseIterable {
    case chinese = "zh-Hans"
    case english = "en"

    var name: String {
        switch self {
        case .chinese: return "简体中文"
        case .english: return "English"
        }
    }

    private static let key = "QuickShot.interfaceLanguage"

    static var current: AppLanguage {
        get { UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .chinese }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

enum L10n {
    static func text(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
        AppLanguage.current == .english ? english() : chinese()
    }
}
