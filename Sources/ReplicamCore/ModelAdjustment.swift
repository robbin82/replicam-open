// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Nachbearbeitung eines fertigen Modells: Maßstab, Boden abschneiden, drehen, ausrichten.
///
/// Die Station rechnet damit das Modell neu (Apples Photogrammetrie mit Zuschnittbox und
/// Transformation) — die Textur entsteht dabei neu, statt verzerrt oder abgeschnitten zu werden.
/// Alle Werte beziehen sich auf das **ursprüngliche** Modell, damit mehrfaches Anwenden nicht
/// aufaddiert.
public struct ModelAdjustment: Sendable, Codable, Equatable {
    /// Faktor auf die Größe; 1 = unverändert.
    public var scale: Double
    /// So viel (Meter, ursprüngliches Modell) wird unten abgeschnitten — Tischplatte, Drehteller.
    public var cutBottom: Double
    /// Drehung um die Hochachse in Grad, damit „vorne“ im Modell vorne ist.
    public var yawDegrees: Double

    public init(scale: Double = 1, cutBottom: Double = 0, yawDegrees: Double = 0) {
        self.scale = scale
        self.cutBottom = cutBottom
        self.yawDegrees = yawDegrees
    }

    public static let identity = ModelAdjustment()

    /// Plausible Grenzen — außerhalb davon ist es ein Tippfehler, keine Messung.
    public static let scaleRange = 0.1...10.0

    public enum AdjustmentError: Error, Equatable, LocalizedError {
        case invalidMeasurement
        case implausibleScale(Double)
        case cutsEverything
        case cutNeedsUnalignedModel

        public var errorDescription: String? {
            switch self {
            case .invalidMeasurement: L("Bitte eine Länge größer als null eingeben.")
            case .implausibleScale(let f):
                L("Das wäre ein Faktor von \(L10n.decimal(f, digits: 2)) — bitte Maß und Achse prüfen.")
            case .cutsEverything: L("So viel abzuschneiden ließe vom Modell nichts übrig.")
            case .cutNeedsUnalignedModel: L("Abschneiden geht nur bei Objekten, nicht bei Räumen.")
            }
        }
    }

    /// Faktor aus einer bekannten Länge: „diese Kante misst in echt 12 cm, im Modell 11,4 cm“.
    public static func scaleFactor(measured: Double, actual: Double) throws -> Double {
        guard measured > 0, actual > 0, measured.isFinite, actual.isFinite else {
            throw AdjustmentError.invalidMeasurement
        }
        let factor = actual / measured
        guard scaleRange.contains(factor) else { throw AdjustmentError.implausibleScale(factor) }
        return factor
    }

    /// Was die Photogrammetrie dafür braucht. `crop == nil` heißt: nicht zuschneiden.
    public struct Geometry: Sendable, Equatable {
        public var cropMin: SIMD3<Double>?
        public var cropMax: SIMD3<Double>?
        /// Skalieren, drehen, verschieben — Unterseite auf y = 0, Mitte über dem Ursprung.
        public var transform: Similarity

        public init(cropMin: SIMD3<Double>? = nil, cropMax: SIMD3<Double>? = nil, transform: Similarity) {
            self.cropMin = cropMin
            self.cropMax = cropMax
            self.transform = transform
        }
    }

    /// Zuschnitt und Transformation für ein Modell mit der Box `min`…`max` (Meter, Hochachse y).
    /// `base`: Ausrichtung, die schon das erste Modell bekam (Räume: auf die ARKit-Welt) — die
    /// Box bezieht sich auf das ausgerichtete Modell, die Photogrammetrie rechnet aber im
    /// Rohsystem. Deshalb hier zusammensetzen; Zuschneiden geht nur ohne `base`.
    public func geometry(min: SIMD3<Double>, max: SIMD3<Double>, base: Similarity = .identity) throws -> Geometry {
        let height = max.y - min.y
        guard cutBottom < height else { throw AdjustmentError.cutsEverything }
        guard cutBottom <= 0 || base == .identity else { throw AdjustmentError.cutNeedsUnalignedModel }
        let floor = min.y + Swift.max(cutBottom, 0)
        // Den Rand großzügig lassen: Die Box schneidet nur unten, nicht seitlich oder oben. Eine
        // Box braucht es auch ohne Abschneiden — ohne sie ignoriert die Photogrammetrie Maßstab
        // und Drehung. Mit `base` (Räume) liegt die Box im ausgerichteten System, die
        // Photogrammetrie rechnet aber im Rohsystem — dort schneidet die Station gar nicht.
        let margin = Swift.max(max.x - min.x, height, max.z - min.z)
        let crops = base == .identity
        let cropMin = crops ? SIMD3(min.x - margin, cutBottom > 0 ? floor : min.y - margin, min.z - margin) : nil
        let cropMax = crops ? SIMD3(max.x + margin, max.y + margin, max.z + margin) : nil

        let yaw = simd_quatd(angle: yawDegrees * .pi / 180, axis: SIMD3(0, 1, 0))
        let anchor = SIMD3((min.x + max.x) / 2, floor, (min.z + max.z) / 2)
        let adjust = Similarity(scale: scale, rotation: yaw, translation: -yaw.act(anchor * scale))
        return Geometry(cropMin: cropMin, cropMax: cropMax, transform: base.then(adjust))
    }
}
