// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Wann dürfen die Aufnahmebilder weg? Nur wenn das fertige Modell nachweislich
/// vollständig auf dem iPhone liegt — sonst wäre eine fehlgeschlagene Übertragung
/// gleichbedeutend mit einer verlorenen Aufnahme.
public enum CleanupPolicy {
    public struct ModelEvidence: Sendable, Equatable {
        public var fileExists: Bool
        public var byteCount: Int64
        /// Prüfsumme der empfangenen Datei gegen die vom Mac gemeldete.
        public var checksumMatches: Bool
        /// Modell ließ sich laden (RealityKit/ModelIO) — eine vollständige, aber
        /// kaputte Datei soll die Bilder nicht kosten.
        public var loadable: Bool

        public init(fileExists: Bool, byteCount: Int64, checksumMatches: Bool, loadable: Bool) {
            self.fileExists = fileExists
            self.byteCount = byteCount
            self.checksumMatches = checksumMatches
            self.loadable = loadable
        }
    }

    public enum Decision: Equatable, Sendable {
        case deleteImages
        case keepImages(reason: String)
    }

    public static func decide(evidence e: ModelEvidence, keepRawImages: Bool) -> Decision {
        if keepRawImages { return .keepImages(reason: L("Einstellung „Rohbilder behalten“ ist aktiv")) }
        guard e.fileExists else { return .keepImages(reason: L("Modelldatei fehlt")) }
        guard e.byteCount > 0 else { return .keepImages(reason: L("Modelldatei ist leer")) }
        guard e.checksumMatches else { return .keepImages(reason: L("Prüfsumme stimmt nicht — Übertragung unvollständig")) }
        guard e.loadable else { return .keepImages(reason: L("Modell lässt sich nicht öffnen")) }
        return .deleteImages
    }

    /// So lange behält der Mac Bilder und Checkpoint nach der Auslieferung — für Nachbearbeitung
    /// (Maßstab, Boden abschneiden, drehen). Auf dem iPhone sind die Bilder da längst weg.
    public static let refineWindow: TimeInterval = 3 * 24 * 3600

    /// Auf dem Mac: Arbeitskopie eines Auftrags löschen — nach Ablauf der Nachbearbeitungsfrist,
    /// sofort, wenn der Nutzer den Scan abschließt, oder nach `retention`, falls sich das iPhone
    /// nie wieder meldet.
    public static func stationShouldPurge(jobFinishedAt: Date?, deliveredAt: Date?, released: Bool = false,
                                          now: Date, retention: TimeInterval = 7 * 24 * 3600) -> Bool {
        if released { return true }
        if let deliveredAt { return now.timeIntervalSince(deliveredAt) > refineWindow }
        guard let finished = jobFinishedAt else { return false }
        return now.timeIntervalSince(finished) > retention
    }
}
