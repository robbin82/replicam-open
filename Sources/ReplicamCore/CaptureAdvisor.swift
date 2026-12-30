// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

public enum ScanKind: String, Sendable, Codable, CaseIterable {
    /// Rundgang um das Objekt mit Apples geführter Objektaufnahme.
    case object
    case room
    /// Feste Kamera, das Objekt dreht sich auf einem Drehteller.
    case turntable

    /// Ein einzelnes Objekt (vom Hintergrund zu trennen) statt einer Umgebung.
    public var isObject: Bool { self != .room }

    /// Eigene Bildserie mit Tiefe und Metadaten je Bild (`images/`, `depth/`, `meta/`)
    /// statt Apples HEIC mit eingebetteten Daten. Der Mac lädt sie Bild für Bild.
    public var hasFrameFiles: Bool { self != .object }

    public var displayName: String {
        switch self {
        case .object: L("Objekt")
        case .room: L("Raum")
        case .turntable: L("Drehteller")
        }
    }

    public var symbolName: String {
        switch self {
        case .object: "cube.transparent"
        case .room: "square.split.bottomrightquarter"
        case .turntable: "rotate.3d"
        }
    }
}

/// Ein Hinweis an den Nutzer. Es gibt nur Hinweise, wenn wirklich etwas zu tun ist —
/// ein gutes Testbild ergibt eine leere Liste.
public struct CaptureHint: Sendable, Equatable, Codable, Identifiable {
    public enum Severity: Int, Sendable, Codable, Comparable {
        case tip = 0, warning = 1, blocker = 2
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    public enum Code: String, Sendable, Codable {
        case tooDark, slightlyDark, tooBright, blownHighlights, harshShadows
        case blurry, lowTexture, lowContrast
    }

    public var id: Code { code }
    public let code: Code
    public let severity: Severity
    public let title: String
    public let advice: String
}

/// Automatische Anpassungen, die die App ohne Rückfrage übernimmt.
public struct CaptureTuning: Sendable, Equatable, Codable {
    /// Photogrammetrie sucht auch in strukturarmen Bereichen nach Merkmalen (langsamer).
    public var highFeatureSensitivity = false
    /// Belichtung und Weißabgleich nach dem Einmessen fixieren — gleichmäßige Textur
    /// über alle Bilder statt Helligkeitssprüngen zwischen den Aufnahmen.
    public var lockExposureAndWhiteBalance = true
    /// Belichtungskorrektur in Blendenstufen (EV), nur relevant bei fixierter Belichtung.
    public var exposureBias: Float = 0

    public init() {}
}

public struct CaptureAssessment: Sendable, Equatable, Codable {
    public var hints: [CaptureHint]
    public var tuning: CaptureTuning
    public var metrics: QualityMetrics

    /// Ein Blocker macht die Aufnahme unbrauchbar — dann nicht starten lassen, ohne nachzufragen.
    public var canProceed: Bool { !hints.contains { $0.severity == .blocker } }
    public var isPerfect: Bool { hints.isEmpty }
}

public enum CaptureAdvisor {
    /// Kantenlänge, auf die jedes Testbild vor der Analyse gebracht wird.
    /// Die Schwellen unten gelten für genau diese Größe.
    public static let analysisSide = 512

    /// Schwellen. Vorläufig aus synthetischen Bildern und Erfahrungswerten abgeleitet —
    /// an echten Aufnahmen des iPhone 15 Pro nachkalibrieren (siehe README, „Kalibrierung“).
    public enum Threshold {
        public static let tooDark = 0.10
        public static let slightlyDark = 0.22
        public static let tooBright = 0.85
        public static let blownHighlights = 0.04
        public static let harshShadows = 0.12
        public static let blurry = 0.0015
        public static let lowTexture = 0.10
        public static let lowContrast = 0.06
    }

    public static func assess(_ image: LumaImage, kind: ScanKind) -> CaptureAssessment {
        let small = ImageQuality.downsample(image, maxSide: analysisSide)
        return assess(metrics: ImageQuality.analyze(small), kind: kind)
    }

    public static func assess(metrics m: QualityMetrics, kind: ScanKind) -> CaptureAssessment {
        var hints: [CaptureHint] = []
        var tuning = CaptureTuning()

        if m.meanLuma < Threshold.tooDark {
            hints.append(.init(code: .tooDark, severity: .blocker, title: L("Viel zu dunkel"),
                               advice: L("Licht einschalten oder ans Fenster gehen. Bei so wenig Licht rauscht jedes Bild und Details gehen verloren.")))
        } else if m.meanLuma < Threshold.slightlyDark {
            hints.append(.init(code: .slightlyDark, severity: .warning, title: L("Etwas dunkel"),
                               advice: L("Mehr Licht verbessert die Textur. Diffuses Licht ist ideal — mehrere Lampen oder bedeckter Himmel.")))
            tuning.exposureBias = 0.3
        }

        if m.meanLuma > Threshold.tooBright {
            hints.append(.init(code: .tooBright, severity: .warning, title: L("Zu hell"),
                               advice: L("Direktes Sonnenlicht meiden. Die Belichtung wird automatisch etwas zurückgenommen.")))
            tuning.exposureBias = min(tuning.exposureBias, -0.7)
        }

        if m.clippedHighlights > Threshold.blownHighlights {
            let advice = kind.isObject
                ? L("Glanzstellen oder Spiegelungen gefunden. Glänzende Flächen matt machen (Mattierungs- oder Scanspray, verfliegt nach Stunden) oder Lichtquelle weicher stellen. Profi-Lösung: Kreuzpolarisation — Polfolie vor der Lampe, Polfilter vor dem iPhone, um 90° gedreht; das löscht Spiegelungen fast ganz. Die Belichtung wird automatisch reduziert.")
                : L("Fenster oder Lampen überstrahlen. Vorhänge halb schließen oder Lampen ausschalten, die direkt ins Bild leuchten.")
            hints.append(.init(code: .blownHighlights, severity: .warning, title: L("Ausgebrannte Stellen"), advice: advice))
            tuning.exposureBias = min(tuning.exposureBias, -0.3)
        }

        if m.clippedShadows > Threshold.harshShadows {
            hints.append(.init(code: .harshShadows, severity: .tip, title: L("Harte Schatten"),
                               advice: L("Schatten werden in die Textur eingebrannt. Eine zweite Lichtquelle von der Gegenseite gleicht das aus.")))
        }

        if m.sharpness < Threshold.blurry {
            hints.append(.init(code: .blurry, severity: .warning, title: L("Unscharf"),
                               advice: L("Linse abwischen und das iPhone ruhiger führen. Unscharfe Bilder kosten Detail und werden später aussortiert.")))
        }

        if m.textureCoverage < Threshold.lowTexture {
            tuning.highFeatureSensitivity = true
            let advice = switch kind {
            case .object:
                L("Wenig Oberflächenstruktur. Das Objekt auf eine gemusterte Unterlage stellen (z. B. Zeitung) — die erweiterte Merkmalssuche ist bereits eingeschaltet.")
            case .turntable:
                // Die Unterlage dreht mit und hilft; was stillsteht, widerspricht der Drehung.
                L("Wenig Oberflächenstruktur. Eine gemusterte Unterlage (z. B. Zeitung) auf den Teller legen — sie dreht mit und hilft. Der Hintergrund dahinter muss aber einfarbig bleiben.")
            case .room:
                L("Kahle Wände geben wenig Anhaltspunkte. Langsam gehen und Kanten, Möbel oder Bilder mit ins Bild nehmen — die erweiterte Merkmalssuche ist bereits eingeschaltet.")
            }
            hints.append(.init(code: .lowTexture, severity: .tip, title: L("Wenig Struktur"), advice: advice))
        }

        if m.contrast < Threshold.lowContrast && m.meanLuma >= Threshold.tooDark {
            hints.append(.init(code: .lowContrast, severity: .tip, title: L("Flaues Bild"),
                               advice: L("Sehr wenig Kontrast — Objekt hebt sich kaum vom Hintergrund ab. Einen kontrastierenden Untergrund wählen.")))
        }

        hints.sort { $0.severity > $1.severity }
        return CaptureAssessment(hints: hints, tuning: tuning, metrics: m)
    }
}
