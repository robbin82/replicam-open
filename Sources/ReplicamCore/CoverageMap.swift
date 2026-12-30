// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Aus welchen Richtungen gibt es Fotos? Raster aus 12 Azimut-Sektoren (je 30°) × 4 Höhenbändern,
/// gezählt werden Kameras je Zelle. Hochachse ist +y, Kamerapositionen im Koordinatensystem des
/// Objekts (z. B. aus den Posen der Rekonstruktion). Die Azimut-Nullrichtung ist beliebig —
/// darum gibt es nur Lückenbreiten, keine „vorne/links“-Angaben.
public struct CoverageMap: Sendable, Equatable, Codable {
    public static let sectorCount = 12
    public static let sectorDegrees = 360 / sectorCount

    public enum Band: Int, Sendable, Codable, CaseIterable {
        /// Unter −15°.
        case below
        /// −15° bis unter 15°.
        case lowSide
        /// 15° bis unter 50°.
        case highSide
        /// Ab 50°.
        case top

        public var title: String {
            switch self {
            case .below: L("von unten")
            case .lowSide: L("seitlich tief")
            case .highSide: L("schräg oben")
            case .top: L("von oben")
            }
        }

        /// Band zu einem Höhenwinkel in Grad (−90…90).
        public static func of(elevation: Double) -> Band {
            if elevation < -15 { return .below }
            if elevation < 15 { return .lowSide }
            if elevation < 50 { return .highSide }
            return .top
        }
    }

    /// Kameras je Zelle, `counts[band.rawValue][sektor]`.
    public private(set) var counts: [[Int]]
    /// Kameras, die nicht einsortiert werden konnten (genau in der Objektmitte, nicht endlich,
    /// falsche Koordinatenzahl).
    public private(set) var skipped: Int

    public init(cameraPositions: [SIMD3<Double>], center: SIMD3<Double>) {
        counts = Array(repeating: Array(repeating: 0, count: Self.sectorCount), count: Band.allCases.count)
        skipped = 0
        for position in cameraPositions {
            guard let (band, sector) = Self.cell(of: position - center) else {
                skipped += 1
                continue
            }
            counts[band.rawValue][sector] += 1
        }
    }

    /// Variante für JSON-Daten. Einträge ohne genau drei Koordinaten zählen als `skipped`.
    public init(cameraPositions: [[Double]], center: [Double]) {
        let c = center.count == 3 ? SIMD3(center[0], center[1], center[2]) : SIMD3<Double>(.nan, .nan, .nan)
        let valid = cameraPositions.filter { $0.count == 3 }.map { SIMD3($0[0], $0[1], $0[2]) }
        self.init(cameraPositions: valid, center: c)
        skipped += cameraPositions.count - valid.count
    }

    /// Zelle für einen Richtungsvektor von der Objektmitte zur Kamera.
    static func cell(of d: SIMD3<Double>) -> (Band, Int)? {
        let horizontal = (d.x * d.x + d.z * d.z).squareRoot()
        guard d.x.isFinite, d.y.isFinite, d.z.isFinite, horizontal > 0 || d.y != 0 else { return nil }
        let elevation = atan2(d.y, horizontal) * 180 / .pi
        var azimuth = atan2(d.z, d.x) * 180 / .pi
        if azimuth < 0 { azimuth += 360 }
        let sector = min(Int(azimuth) / sectorDegrees, sectorCount - 1)
        return (Band.of(elevation: elevation), sector)
    }

    public func count(_ band: Band, sector: Int) -> Int {
        counts[band.rawValue][sector]
    }

    /// Anteil abgedeckter Zellen (mindestens `minPerCell` Kameras).
    ///
    /// Das Band „von unten“ zählt nur mit, wenn es dort überhaupt ein Bild gibt. Grund: Viele
    /// Objekte werden stehend gescannt und später plan abgeschnitten — eine fehlende Unterseite
    /// ist dann gewollt und soll den Wert nicht auf 75 % deckeln. Wer umgedreht hat, will die
    /// Unterseite haben, dann zählt sie voll.
    public func coveredFraction(minPerCell: Int = 2) -> Double {
        let bands = counts[Band.below.rawValue].contains { $0 > 0 } ? Band.allCases : [.lowSide, .highSide, .top]
        let cells = bands.flatMap { counts[$0.rawValue] }
        return Double(cells.filter { $0 >= minPerCell }.count) / Double(cells.count)
    }

    /// Lücken, zusammengefasst und für Laien formuliert. Reihenfolge: unten, oben, seitlich (größte zuerst).
    ///
    /// - Unten/oben: Lücke, wenn weniger als die Hälfte der Sektoren des Bands abgedeckt ist.
    ///   Pro Sektor zu zählen wäre zu streng — nahe am Pol liegen die Sektoren dicht beieinander.
    /// - Seitlich: Ein Sektor gilt als abgedeckt, wenn „seitlich tief“ und „schräg oben“ zusammen
    ///   `minPerCell` Bilder haben. Benachbarte leere Sektoren werden ringförmig (über 0°/360°)
    ///   zu einer Lücke verbunden.
    public func gaps(minPerCell: Int = 2) -> [CoverageGap] {
        var result: [CoverageGap] = []
        let half = Self.sectorCount / 2

        let below = counts[Band.below.rawValue]
        if below.reduce(0, +) == 0 {
            result.append(CoverageGap(kind: .below, message: L("Von unten keine Bilder — Objekt umdrehen und eine Runde ergänzen")))
        } else if below.filter({ $0 >= minPerCell }).count < half {
            result.append(CoverageGap(kind: .below, message: L("Von unten kaum Bilder — Objekt umdrehen und eine Runde ergänzen")))
        }

        let top = counts[Band.top.rawValue]
        if top.reduce(0, +) == 0 {
            result.append(CoverageGap(kind: .top, message: L("Von oben fehlen Bilder — iPhone steil über das Objekt halten und eine Runde ergänzen")))
        } else if top.filter({ $0 >= minPerCell }).count < half {
            result.append(CoverageGap(kind: .top, message: L("Von oben nur wenige Bilder — steil von oben eine Runde ergänzen")))
        }

        result += sideGaps(minPerCell: minPerCell)
        return result
    }

    func sideGaps(minPerCell: Int) -> [CoverageGap] {
        let n = Self.sectorCount
        let empty = (0..<n).map {
            counts[Band.lowSide.rawValue][$0] + counts[Band.highSide.rawValue][$0] < minPerCell
        }
        guard empty.contains(true) else { return [] }
        guard empty.contains(false) else {
            return [CoverageGap(kind: .side, message: L("Seitlich fehlen Bilder rundum — eine Runde auf Höhe des Objekts aufnehmen"),
                                startSector: 0, sectorSpan: n)]
        }
        // Bei einem abgedeckten Sektor anfangen, dann zerfällt der Ring nie in zwei Stücke.
        let anchor = empty.firstIndex(of: false)!
        var gaps: [CoverageGap] = []
        var runStart: Int?
        for step in 1...n {
            let s = (anchor + step) % n
            if empty[s] {
                if runStart == nil { runStart = s }
                continue
            }
            guard let start = runStart else { continue }
            let span = (s - start + n) % n
            let degrees = span * Self.sectorDegrees
            gaps.append(CoverageGap(kind: .side, message: L("Seitliche Lücke von etwa \(degrees)° — dort eine Runde nachholen"),
                                    startSector: start, sectorSpan: span))
            runStart = nil
        }
        return gaps.sorted { $0.sectorSpan > $1.sectorSpan }
    }
}

public struct CoverageGap: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable {
        case below, top, side
    }

    public var kind: Kind
    public var message: String
    /// Nur bei `side`: erster leerer Sektor und Anzahl Sektoren (für eine Ringanzeige).
    public var startSector: Int
    public var sectorSpan: Int

    public var degrees: Int { sectorSpan * CoverageMap.sectorDegrees }

    public init(kind: Kind, message: String, startSector: Int = 0, sectorSpan: Int = 0) {
        self.kind = kind
        self.message = message
        self.startSector = startSector
        self.sectorSpan = sectorSpan
    }
}
