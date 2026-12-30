// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Sprache von App und Station. Die Texte stehen im Code auf Deutsch, die Übersetzungen je Sprache in
/// `Resources/<sprache>.lproj/Localizable.strings` — eine Datei für App **und** Station.
/// Neue Sprache: Ordner kopieren, übersetzen, hier in `supported` und in `App/project.yml` eintragen.
public enum L10n {
    /// Die erste Sprache gilt, wenn keine der Nutzersprachen dabei ist.
    public static let supported = ["en", "de"]

    /// Für Tests: feste Sprache, unabhängig vom Rechner.
    @TaskLocal public static var override: String?

    public static var language: String {
        if let forced = override ?? ProcessInfo.processInfo.environment["REPLICAM_LANGUAGE"], supported.contains(forced) {
            return forced
        }
        return Bundle.preferredLocalizations(from: supported, forPreferences: Locale.preferredLanguages).first ?? supported[0]
    }

    static func table(_ language: String) -> Bundle {
        Bundle.module.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .module
    }

    /// Kommazahl in der Schreibweise der Sprache („4,46“ bzw. „4.46“).
    public static func decimal(_ value: Double, digits: Int) -> String {
        String(format: "%.\(digits)f", locale: Locale(identifier: language), value)
    }
}

/// Übersetzt einen Text. Fehlt die Übersetzung, erscheint der deutsche Text aus dem Code.
public func L(_ key: String.LocalizationValue) -> String {
    let language = L10n.language
    return String(localized: key, bundle: L10n.table(language), locale: Locale(identifier: language))
}
