// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ReplicamCore

@Suite("Abdeckungskarte")
struct CoverageMapTests {
    let center = SIMD3<Double>(0, 0.1, 0)

    /// Kameras auf einem Ring um die Objektmitte. Winkel in Grad, 5° neben den Sektorgrenzen.
    func ring(elevation: Double, azimuths: [Double], radius: Double = 0.5) -> [SIMD3<Double>] {
        azimuths.map { az in
            let e = elevation * .pi / 180, a = az * .pi / 180
            return center + radius * SIMD3(cos(e) * cos(a), sin(e), cos(e) * sin(a))
        }
    }

    let fullCircle = Array(stride(from: 5.0, to: 360, by: 10))

    @Test func sortsCamerasIntoBandsAndSectors() {
        let map = CoverageMap(cameraPositions: ring(elevation: 0, azimuths: [5, 35]) + ring(elevation: 30, azimuths: [65])
                              + ring(elevation: 70, azimuths: [95]) + ring(elevation: -40, azimuths: [355]),
                              center: center)
        #expect(map.count(.lowSide, sector: 0) == 1)
        #expect(map.count(.lowSide, sector: 1) == 1)
        #expect(map.count(.highSide, sector: 2) == 1)
        #expect(map.count(.top, sector: 3) == 1)
        #expect(map.count(.below, sector: 11) == 1)
        #expect(map.counts.flatMap { $0 }.reduce(0, +) == 5)
    }

    @Test func bandBoundaries() {
        #expect(CoverageMap.Band.of(elevation: -15.01) == .below)
        #expect(CoverageMap.Band.of(elevation: -15) == .lowSide)
        #expect(CoverageMap.Band.of(elevation: 15) == .highSide)
        #expect(CoverageMap.Band.of(elevation: 50) == .top)
        #expect(CoverageMap.Band.of(elevation: 90) == .top)
    }

    @Test func cameraAtCenterOrMalformedIsSkipped() {
        let map = CoverageMap(cameraPositions: [[0, 0.1, 0], [1, 2], [0.5, 0.1, 0]], center: [0, 0.1, 0])
        #expect(map.skipped == 2)
        #expect(map.counts.flatMap { $0 }.reduce(0, +) == 1)
    }

    @Test func fullSideRingsReportBelowAndTopButNoSideGap() {
        L10n.$override.withValue("de") {
        let map = CoverageMap(cameraPositions: ring(elevation: 0, azimuths: fullCircle)
                              + ring(elevation: 35, azimuths: fullCircle), center: center)
        let gaps = map.gaps()
        #expect(gaps.map(\.kind) == [.below, .top])
        #expect(gaps.allSatisfy { !$0.message.isEmpty })
        #expect(gaps[0].message.contains("unten"))
        #expect(gaps[1].message.contains("oben"))
        }
    }

    @Test func halfCircleIsOneSideGapOf180Degrees() {
        let half = Array(stride(from: 5.0, to: 180, by: 10))
        let map = CoverageMap(cameraPositions: ring(elevation: 0, azimuths: half), center: center)
        let side = map.gaps().filter { $0.kind == .side }
        #expect(side.count == 1)
        #expect(side.first?.degrees == 180)
        #expect(side.first?.message.contains("180°") == true)
    }

    @Test func gapAcrossZeroIsOneGap() {
        // Abgedeckt 60…300°, leer 300…60° — über 0° hinweg.
        let arc = Array(stride(from: 65.0, to: 300, by: 10))
        let map = CoverageMap(cameraPositions: ring(elevation: 0, azimuths: arc), center: center)
        let side = map.gaps().filter { $0.kind == .side }
        #expect(side.count == 1)
        #expect(side.first?.degrees == 120)
        #expect(side.first?.startSector == 10)
    }

    @Test func twoSeparateSideGapsLargestFirst() {
        // Leer: 0…30° und 180…270°.
        let covered = fullCircle.filter { !($0 < 30 || (180..<270).contains($0)) }
        let side = CoverageMap(cameraPositions: ring(elevation: 0, azimuths: covered), center: center)
            .gaps().filter { $0.kind == .side }
        #expect(side.map(\.degrees) == [90, 30])
    }

    @Test func sideCoverageCombinesLowAndHighBand() {
        // Je Sektor ein Bild tief und eines schräg oben — zusammen genug.
        let low = Array(stride(from: 5.0, to: 360, by: 30))
        let high = Array(stride(from: 15.0, to: 360, by: 30))
        let map = CoverageMap(cameraPositions: ring(elevation: 0, azimuths: low) + ring(elevation: 30, azimuths: high),
                              center: center)
        #expect(map.gaps().filter { $0.kind == .side }.isEmpty)
    }

    @Test func noImagesAtAllMeansSideGapAllAround() {
        let gaps = CoverageMap(cameraPositions: [SIMD3<Double>](), center: center).gaps()
        #expect(gaps.map(\.kind) == [.below, .top, .side])
        #expect(gaps.last?.degrees == 360)
    }

    @Test func fewImagesFromBelowStillReported() {
        L10n.$override.withValue("de") {
        let map = CoverageMap(cameraPositions: ring(elevation: -40, azimuths: [5, 15, 35, 45]), center: center)
        let below = map.gaps().first { $0.kind == .below }
        #expect(below?.message.contains("kaum") == true)
        }
    }

    @Test func coveredFractionIgnoresBottomUntilFlipped() {
        let sides = ring(elevation: 0, azimuths: fullCircle) + ring(elevation: 35, azimuths: fullCircle)
        let standing = CoverageMap(cameraPositions: sides, center: center)
        #expect(abs(standing.coveredFraction() - 24.0 / 36) < 1e-12)

        let flipped = CoverageMap(cameraPositions: sides + ring(elevation: -40, azimuths: fullCircle), center: center)
        #expect(abs(flipped.coveredFraction() - 36.0 / 48) < 1e-12)

        let complete = CoverageMap(cameraPositions: sides + ring(elevation: -40, azimuths: fullCircle)
                                   + ring(elevation: 70, azimuths: fullCircle), center: center)
        #expect(complete.coveredFraction() == 1)
        #expect(complete.gaps().isEmpty)
    }

    @Test func roundTripsThroughJSON() throws {
        let map = CoverageMap(cameraPositions: ring(elevation: 0, azimuths: fullCircle), center: center)
        let decoded = try JSONDecoder().decode(CoverageMap.self, from: JSONEncoder().encode(map))
        #expect(decoded == map)
    }
}
