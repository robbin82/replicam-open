// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Eine Runde am Drehteller. Die Kamera steht fest, nur ihre Höhe ändert sich zwischen den Runden.
public enum TurntableRing: Int, Sendable, Codable, CaseIterable {
    /// Kamera auf Objekthöhe.
    case middle
    /// Kamera schräg von oben (etwa 30–45°).
    case high
    /// Objekt umgedreht, Kamera wieder auf Objekthöhe — erfasst die Unterseite.
    case flipped

    public var title: String {
        switch self {
        case .middle: L("Runde 1 · Seitlich")
        case .high: L("Runde 2 · Von oben")
        case .flipped: L("Runde 3 · Umgedreht")
        }
    }

    public var instruction: String {
        switch self {
        case .middle: L("iPhone auf Höhe des Objekts. Teller in kleinen Schritten drehen und kurz loslassen — die App löst aus, sobald das Bild ruhig steht.")
        case .high: L("iPhone höher stellen und schräg von oben auf das Objekt richten, dann „Weiter“ tippen und wieder schrittweise drehen.")
        case .flipped: L("Objekt auf die Seite oder auf den Kopf legen, iPhone zurück auf Objekthöhe, dann „Weiter“ tippen. Diese Runde ist optional, aber nötig für eine geschlossene Unterseite.")
        }
    }
}

/// Löst am Drehteller aus, wenn das Bild ruhig steht und sich genug vom letzten Foto unterscheidet.
///
/// Funktioniert für Drehen von Hand (drehen, loslassen, auslösen) ebenso wie später für einen
/// Schrittmotor (Schritt, Halt, auslösen). Belichtung und Weißabgleich müssen fixiert sein,
/// sonst gelten Helligkeitsschwankungen als Bewegung.
public struct TurntableTrigger: Sendable {
    public struct Policy: Sendable, Equatable {
        /// Helligkeitsunterschied (0…255), ab dem ein Pixel als verändert gilt — über dem Rauschen.
        public var pixelDelta: Int = 16
        /// Höchstens so viel Anteil veränderter Pixel zwischen zwei Folgebildern gilt als „ruhig“.
        public var stillFraction: Double = 0.004
        /// So viele ruhige Folgebilder in Serie, bevor ausgelöst wird (bei 30 fps etwa 0,13 s).
        public var stillFrames: Int = 4
        /// Mindestanteil veränderter Pixel gegenüber dem letzten Foto — sonst ist es dieselbe Ansicht.
        public var minChange: Double = 0.015
        /// Ein Schritt gilt als zu groß, wenn er so viel mal größer ist als der übliche Schritt der
        /// Runde (Median). Relativ statt absolut: Wie viele Pixel sich ändern, hängt davon ab, wie
        /// groß das Objekt im Bild ist. Die Photogrammetrie braucht gleichmäßige Überlappung.
        public var largeStepFactor: Double = 2.5
        /// Erst ab so vielen Schritten ist der Median aussagekräftig.
        public var stepsForMedian: Int = 3
        /// Ziel je Runde: 36 Bilder ≈ 10° pro Schritt.
        public var targetPerRing: Int = 36

        public init() {}
    }

    public enum Decision: Sendable, Equatable {
        /// Bild bewegt sich (Teller dreht oder Hand im Bild).
        case moving
        /// Ruhig, aber noch nicht lange genug.
        case settling
        /// Ruhig, aber kaum anders als das letzte Foto — weiterdrehen.
        case unchanged
        /// Jetzt auslösen. `largeStep`: der Schritt war zu groß, kleiner drehen.
        case capture(largeStep: Bool)
        /// Pausiert (iPhone wird umgestellt) — nie auslösen.
        case paused
    }

    public let policy: Policy
    private var previous: LumaImage?
    private var lastShot: LumaImage?
    private var stillCount = 0
    private var stepChanges: [Double] = []
    /// Pausiert löst der Auslöser nie aus, etwa während das iPhone für die nächste Runde umgestellt wird.
    public private(set) var isPaused = false

    public init(policy: Policy = Policy()) {
        self.policy = policy
    }

    /// Neue Runde: Das nächste ruhige Bild wird wieder sofort aufgenommen.
    public mutating func startRing() {
        lastShot = nil
        stillCount = 0
        stepChanges = []
    }

    /// Anhalten: Bis `resume()` wird nichts aufgenommen.
    public mutating func pause() {
        isPaused = true
    }

    /// Weiter: Ruhe aus der Pause zählt nicht — erst nach frischen ruhigen Folgebildern wird ausgelöst,
    /// damit das Antippen des iPhones kein verwackeltes Bild erzeugt. Das letzte Foto der Runde bleibt
    /// Vergleichsbasis, dieselbe Ansicht wird also nicht doppelt aufgenommen.
    public mutating func resume() {
        isPaused = false
        previous = nil
        stillCount = 0
    }

    public mutating func offer(_ frame: LumaImage) -> Decision {
        guard !isPaused else { return .paused }
        defer { previous = frame }
        guard let previous, previous.width == frame.width, previous.height == frame.height,
              Self.changedFraction(previous, frame, delta: policy.pixelDelta) <= policy.stillFraction else {
            stillCount = 0
            return .moving
        }
        stillCount += 1
        guard stillCount >= policy.stillFrames else { return .settling }

        guard let lastShot, lastShot.width == frame.width, lastShot.height == frame.height else {
            self.lastShot = frame
            stillCount = 0
            return .capture(largeStep: false)
        }
        let change = Self.changedFraction(lastShot, frame, delta: policy.pixelDelta)
        guard change >= policy.minChange else { return .unchanged }
        self.lastShot = frame
        stillCount = 0
        let large = stepChanges.count >= policy.stepsForMedian
            && change > policy.largeStepFactor * Self.median(stepChanges)
        stepChanges.append(change)
        return .capture(largeStep: large)
    }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    /// Anteil der Pixel, die sich um mindestens `delta` unterscheiden. Beide Bilder gleich groß.
    public static func changedFraction(_ a: LumaImage, _ b: LumaImage, delta: Int) -> Double {
        precondition(a.width == b.width && a.height == b.height, "Bildgrößen müssen gleich sein")
        var changed = 0
        for i in a.pixels.indices where abs(Int(a.pixels[i]) - Int(b.pixels[i])) >= delta {
            changed += 1
        }
        return Double(changed) / Double(a.pixels.count)
    }
}
