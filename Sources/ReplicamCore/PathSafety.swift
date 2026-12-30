// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

public enum PathSafetyError: Error, Equatable, LocalizedError {
    case empty
    case absolute
    case traversal
    case invalidCharacter
    case tooDeep

    public var errorDescription: String? {
        switch self {
        case .empty: L("Leerer Dateiname")
        case .absolute: L("Absoluter Pfad nicht erlaubt")
        case .traversal: L("Pfad verlässt das Zielverzeichnis")
        case .invalidCharacter: L("Unzulässiges Zeichen im Dateinamen")
        case .tooDeep: L("Pfad zu tief verschachtelt")
        }
    }
}

/// Dateinamen kommen über das Netz — sie dürfen nie aus dem Auftragsordner hinausführen.
public enum PathSafety {
    static let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))

    /// Prüft einen relativen Pfad aus höchstens `maxDepth` Komponenten, jede nur aus
    /// Buchstaben, Ziffern, `.`, `_`, `-`. Liefert die Komponenten.
    public static func validate(_ relative: String, maxDepth: Int = 3) throws -> [String] {
        guard !relative.isEmpty else { throw PathSafetyError.empty }
        guard !relative.hasPrefix("/"), !relative.hasPrefix("~") else { throw PathSafetyError.absolute }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for part in parts {
            guard !part.isEmpty else { throw PathSafetyError.empty }
            guard part != ".", part != "..", !part.hasPrefix("..") else { throw PathSafetyError.traversal }
            guard part.unicodeScalars.allSatisfy(allowed.contains),
                  part.unicodeScalars.allSatisfy(\.isASCII) else { throw PathSafetyError.invalidCharacter }
        }
        // Erst nach der Komponentenprüfung: ein Angriff soll als Traversal gemeldet werden.
        guard parts.count <= maxDepth else { throw PathSafetyError.tooDeep }
        return parts
    }

    /// Löst den Pfad unter `root` auf und prüft zusätzlich das Ergebnis (Defense in Depth).
    public static func resolve(_ relative: String, under root: URL) throws -> URL {
        let parts = try validate(relative)
        let base = root.standardizedFileURL
        let url = parts.reduce(base) { $0.appendingPathComponent($1) }.standardizedFileURL
        guard url.path.hasPrefix(base.path + "/") else { throw PathSafetyError.traversal }
        return url
    }
}
