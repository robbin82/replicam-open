// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Eintrag in der Scan-Bibliothek auf dem iPhone.
public struct ScanRecord: Sendable, Codable, Equatable, Identifiable {
    public enum Status: String, Sendable, Codable {
        /// Bilder liegen auf dem iPhone, noch nicht beim Mac.
        case captured
        /// Beim Mac in Arbeit.
        case processing
        /// Modell liegt auf dem iPhone.
        case ready
        case failed
    }

    public let id: UUID
    public var name: String
    public var kind: ScanKind
    public var createdAt: Date
    public var status: Status
    public var plan: ReconstructionPlan?
    public var report: QualityReport?
    /// Dateien des fertigen Modells, relativ zum Scan-Ordner.
    public var modelFiles: [String]
    public var imageCount: Int
    public var imagesDeleted: Bool
    public var failureReason: String?
    public var notes: String
    /// Wann das erste Modell ankam — ab da läuft die Nachbearbeitungsfrist auf dem Mac.
    public var deliveredAt: Date?
    /// Höhe des unbearbeiteten Modells (Meter); Bezug für „unten abschneiden“.
    public var originalHeight: Double?
    /// Der Nutzer hat den Scan abgeschlossen, der Mac hat seine Rohdaten gelöscht.
    public var released: Bool?

    public init(id: UUID = UUID(), name: String, kind: ScanKind, createdAt: Date = Date(),
                imageCount: Int = 0) {
        self.id = id
        self.name = name
        self.kind = kind
        self.createdAt = createdAt
        self.status = .captured
        self.plan = nil
        self.report = nil
        self.modelFiles = []
        self.imageCount = imageCount
        self.imagesDeleted = false
        self.failureReason = nil
        self.notes = ""
    }

    /// Hauptmodell zur Anzeige (immer USDZ).
    public var primaryModel: String? { modelFiles.first { $0.hasSuffix(".usdz") } }

    /// Bis wann der Mac Bilder und Checkpoint für die Nachbearbeitung behält.
    public var refinableUntil: Date? {
        guard status == .ready, released != true, let deliveredAt else { return nil }
        return deliveredAt.addingTimeInterval(CleanupPolicy.refineWindow)
    }

    public func canRefine(now: Date = Date()) -> Bool {
        guard let until = refinableUntil, originalHeight != nil else { return false }
        return now < until
    }

    /// Kann (erneut) an den Mac geschickt werden — nur solange die Bilder noch da sind.
    public var canSubmit: Bool { !imagesDeleted && (status == .captured || status == .failed) }

    public static func defaultName(kind: ScanKind, date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let (y, mo, d, h, mi) = (c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
        let stamp = L10n.language == "de" ? String(format: "%02d.%02d.%04d %02d:%02d", d, mo, y, h, mi)
                                          : String(format: "%04d-%02d-%02d %02d:%02d", y, mo, d, h, mi)
        return "\(kind.displayName) \(stamp)"
    }
}

public enum MeasurementFormatting {
    /// „12,4 × 8,1 × 30,0 cm“ für Objekte, „4,21 × 2,48 × 3,90 m“ für Räume.
    /// Reihenfolge Breite × Höhe × Tiefe.
    public static func format(_ d: Dimensions) -> String {
        let largest = max(d.width, d.height, d.depth)
        let (factor, unit, digits) = largest < 1.0 ? (100.0, "cm", 1) : (1.0, "m", 2)
        let parts = [d.width, d.height, d.depth].map { L10n.decimal($0 * factor, digits: digits) }
        return parts.joined(separator: " × ") + " " + unit
    }

    /// Eine Länge: „11,4 cm“ unter einem Meter, sonst „4,46 m“.
    public static func length(_ meters: Double) -> String {
        meters < 1.0 ? L10n.decimal(meters * 100, digits: 1) + " cm" : L10n.decimal(meters, digits: 2) + " m"
    }
}
