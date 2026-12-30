// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Legt den Fußboden eines Raummodells waagerecht auf y = 0.
///
/// Die Photogrammetrie kennt über die Schwerkraft der Bilder ungefähr „oben“, bleibt aber ein
/// paar Grad schief, und Ausreißer unter dem Boden verschieben die Höhe. Hier wird der Boden
/// direkt im Netz gesucht: die tiefste große, waagerechte Fläche — nicht die größte,
/// denn Bett oder Tisch können mehr sichtbare Fläche haben als der verstellte Boden.
public enum FloorLeveling {
    public struct Result: Sendable, Equatable {
        /// Dreht die Bodenebene auf die Waagerechte, Boden auf y = 0, Bodenmitte über dem Ursprung.
        public var transform: Similarity
        /// So schief lag der Boden vorher.
        public var tiltDegrees: Double
        /// Gefundene Bodenfläche in m².
        public var floorArea: Double
    }

    /// `maxTilt`: steilere Flächen sind Wand oder Rampe, kein Boden.
    /// `minimumArea`: darunter ist es ein Stück Teppich oder Rauschen, keine verlässliche Ebene.
    public static func level(_ mesh: TriangleMesh, maxTiltDegrees: Double = 15,
                             minimumArea: Double = 0.5) -> Result? {
        let minUp = cos(maxTiltDegrees * .pi / 180)
        var faces: [(center: SIMD3<Double>, area: Double)] = []
        for t in mesh.triangles {
            let a = SIMD3<Double>(mesh.positions[Int(t.x)])
            let b = SIMD3<Double>(mesh.positions[Int(t.y)])
            let c = SIMD3<Double>(mesh.positions[Int(t.z)])
            let cross = simd_cross(b - a, c - a)
            let length = simd_length(cross)
            // Beide Richtungen: Im Vorschaumodell zeigen Bodendreiecke teils nach unten
            // (gemessen). Die Decke stört nicht, gesucht wird die tiefste Schicht.
            guard length > 0, abs(cross.y) / length >= minUp else { continue }
            faces.append(((a + b + c) / 3, length / 2))
        }
        guard let height = floorHeight(faces) else { return nil }

        // Ebene in zwei Runden anpassen: grob um die gefundene Höhe, dann eng um die Ebene.
        var plane = (a: 0.0, b: 0.0, c: height)
        var band = 0.15
        var used: [(center: SIMD3<Double>, area: Double)] = []
        for _ in 0..<3 {
            used = faces.filter { abs($0.center.y - (plane.a * $0.center.x + plane.b * $0.center.z + plane.c)) < band }
            guard let fit = fitPlane(used) else { return nil }
            plane = fit
            band = 0.04
        }
        let area = used.reduce(0) { $0 + $1.area }
        guard area >= minimumArea else { return nil }

        let normal = simd_normalize(SIMD3(-plane.a, 1, -plane.b))
        let rotation = simd_quatd(from: normal, to: SIMD3(0, 1, 0))
        let centroid = used.reduce(SIMD3<Double>.zero) { $0 + $1.center * $1.area } / area
        let onPlane = SIMD3(centroid.x, plane.a * centroid.x + plane.b * centroid.z + plane.c, centroid.z)
        return Result(transform: Similarity(rotation: rotation, translation: -rotation.act(onPlane)),
                      tiltDegrees: acos(min(normal.y, 1)) * 180 / .pi,
                      floorArea: area)
    }

    /// Mehr Neigung im fertigen Modell gilt als missglückte Ausrichtung.
    public static let acceptedTiltDegrees = 3.0
    /// Höher ist kaum ein Wohnraum; der gekippte Raum war 8,5 m „hoch“.
    public static let maxRoomHeight = 5.0

    /// Schlusskontrolle am fertigen Raummodell: Hinweis, wenn der Boden schief liegt oder gar
    /// nicht waagerecht zu finden ist (Modell gekippt), sonst `nil`. Gemessen: Ein Lauf
    /// auf einem alten Zwischenstand der Photogrammetrie kam um ~90° gekippt heraus.
    public static func verdict(_ mesh: TriangleMesh) -> String? {
        // Gekippt liegt eine Wand unten und gilt selbst als „Boden“ — dann verrät es die Höhe.
        let ys = mesh.positions.map(\.y)
        let height = Double((ys.max() ?? 0) - (ys.min() ?? 0))
        guard let check = level(mesh), height <= maxRoomHeight else {
            return L("Achtung: Im fertigen Modell liegt kein Boden waagerecht — der Raum ist vermutlich gekippt. Bitte neu berechnen.")
        }
        guard check.tiltDegrees <= acceptedTiltDegrees else {
            return L("Achtung: Der Boden ist im fertigen Modell um \(Int(check.tiltDegrees.rounded()))° geneigt — Ausrichtung prüfen.")
        }
        return nil
    }

    /// Höhe der tiefsten Schicht, die mindestens 30 % der Fläche der stärksten Schicht hat.
    /// Schichten sind 10 cm hoch, damit ein leicht schiefer Boden nicht zerfällt.
    static func floorHeight(_ faces: [(center: SIMD3<Double>, area: Double)]) -> Double? {
        guard !faces.isEmpty else { return nil }
        let bin = 0.05
        var bins: [Int: Double] = [:]
        for f in faces { bins[Int((f.center.y / bin).rounded(.down)), default: 0] += f.area }
        // Gleitendes Fenster über zwei Schichten.
        let windows = bins.keys.map { k in (k, bins[k, default: 0] + bins[k + 1, default: 0]) }
        guard let strongest = windows.map(\.1).max(), strongest > 0 else { return nil }
        let lowest = windows.filter { $0.1 >= strongest * 0.3 }.map(\.0).min()!
        return (Double(lowest) + 1) * bin
    }

    /// Flächengewichtete Ausgleichsebene y = a·x + b·z + c (kleinste Quadrate).
    static func fitPlane(_ faces: [(center: SIMD3<Double>, area: Double)]) -> (a: Double, b: Double, c: Double)? {
        guard faces.count >= 3 else { return nil }
        var m = simd_double3x3()
        var r = SIMD3<Double>.zero
        for f in faces {
            let row = SIMD3(f.center.x, f.center.z, 1)
            m += f.area * simd_double3x3(rows: [row * row.x, row * row.y, row * row.z])
            r += f.area * f.center.y * row
        }
        guard abs(m.determinant) > 1e-12 else { return nil }
        let s = m.inverse * r
        return (s.x, s.y, s.z)
    }
}
