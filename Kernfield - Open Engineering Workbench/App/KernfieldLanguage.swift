import Foundation

/// User-selected display language. The explicit preference is deliberately
/// independent from the macOS region: engineering notation remains stable
/// while the interface can be switched at any time.
///
/// Localization model
/// ------------------
/// English is the source language. Every user-facing string is written in
/// English in code and translated in `Localizable.xcstrings`:
/// - SwiftUI literals (`Text("…")`, `Button("…")`, `.help("…")`) are looked up
///   through the `\.locale` environment set at the window root.
/// - Strings produced outside views (status messages, errors, titles) use
///   `L("…")`, which resolves against the language selected in Kernfield,
///   not against the macOS language.
enum KernfieldLanguage: String, CaseIterable, Identifiable {
    case german
    case english

    static let defaultsKey = "Kernfield.language"
    /// `KERNFIELD_LANGUAGE=english|german` overrides the stored preference
    /// (used by the test scheme so assertions see the English source text).
    static var current: KernfieldLanguage {
        if let forced = ProcessInfo.processInfo.environment["KERNFIELD_LANGUAGE"].flatMap(KernfieldLanguage.init(rawValue:)) {
            return forced
        }
        return KernfieldLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .german
    }

    var id: String { rawValue }
    var title: String { self == .german ? "Deutsch" : "English" }
    var localeIdentifier: String { self == .german ? "de_DE" : "en_US" }
    var locale: Locale { Locale(identifier: localeIdentifier) }

    /// The compiled German string table inside the app bundle.
    fileprivate static let germanBundle: Bundle? = Bundle.main
        .path(forResource: "de", ofType: "lproj")
        .flatMap(Bundle.init(path:))
}

/// Localizes a user-facing string produced outside SwiftUI views.
///
/// The literal is the English source text; interpolations become format
/// arguments, exactly as with `String(localized:)`. Xcode extracts these
/// literals into `Localizable.xcstrings`.
func L(_ value: String.LocalizationValue, language: KernfieldLanguage = .current) -> String {
    switch language {
    case .german:
        return String(localized: value, bundle: KernfieldLanguage.germanBundle ?? .main, locale: language.locale)
    case .english:
        // A table that never exists makes Foundation return the English source
        // text, independent of the macOS system language.
        return String(localized: value, table: "KernfieldEnglishSource", bundle: .main, locale: language.locale)
    }
}

