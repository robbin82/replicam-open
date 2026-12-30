// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Druck-STL für den Slicer auf dem Mac ablegen: lesbarer Dateiname aus dem Scan-Namen.
///
/// Der Name kommt vom iPhone, also über das Netz — er wird auf harmlose Zeichen reduziert,
/// statt ihn nur zu prüfen: Ein Scan heißt „Tüte (groß)“, nicht `tuete_gross`.
public enum SlicerExport {
    public static let maxNameLength = 60

    /// `Tüte (groß) 1a2b3c4d.stl` — die ersten 8 Zeichen der Auftragsnummer halten
    /// gleichnamige Scans auseinander.
    public static func fileName(scanName: String, jobID: UUID) -> String {
        let allowed = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: " -_.,()"))
        var cleaned = String(String.UnicodeScalarView(scanName.unicodeScalars.map { allowed.contains($0) ? $0 : "-" }))
        // Keine versteckten Dateien, keine Punkte am Rand, nichts Leeres.
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        if cleaned.isEmpty { cleaned = L("Scan") }
        let short = String(cleaned.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
        return "\(short) \(jobID.uuidString.prefix(8).lowercased()).stl"
    }
}
