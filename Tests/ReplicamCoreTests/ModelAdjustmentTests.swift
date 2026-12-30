// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ReplicamCore
import simd

@Suite("Nachbearbeitung")
struct ModelAdjustmentTests {
    let min = SIMD3<Double>(-0.1, 0.02, -0.05)
    let max = SIMD3<Double>(0.1, 0.32, 0.05)

    /// Wendet die Transformation an wie die Photogrammetrie: erst skalieren, dann drehen, dann verschieben.
    func apply(_ g: ModelAdjustment.Geometry, _ p: SIMD3<Double>) -> SIMD3<Double> {
        g.transform.apply(p)
    }

    @Test func scaleFromKnownLength() throws {
        #expect(try ModelAdjustment.scaleFactor(measured: 0.114, actual: 0.12) == 0.12 / 0.114)
    }

    @Test func rejectsTyposAndZero() {
        #expect(throws: ModelAdjustment.AdjustmentError.invalidMeasurement) {
            try ModelAdjustment.scaleFactor(measured: 0, actual: 0.1)
        }
        // cm statt mm eingetippt: Faktor 100 ist kein Maßstabsfehler.
        #expect(throws: ModelAdjustment.AdjustmentError.self) {
            try ModelAdjustment.scaleFactor(measured: 0.12, actual: 12)
        }
    }

    @Test func identityStillPutsModelOnTheFloor() throws {
        let g = try ModelAdjustment.identity.geometry(min: min, max: max)
        // Box ohne Abschneiden: ringsum Rand, auch unten (ohne Box ignoriert Apple die Transformation).
        let cropMin = try #require(g.cropMin), cropMax = try #require(g.cropMax)
        #expect(cropMin.x < min.x && cropMin.y < min.y && cropMin.z < min.z)
        #expect(cropMax.x > max.x && cropMax.y > max.y && cropMax.z > max.z)
        let bottomCenter = apply(g, SIMD3(0, 0.02, 0))
        #expect(abs(bottomCenter.x) < 1e-12 && abs(bottomCenter.y) < 1e-12 && abs(bottomCenter.z) < 1e-12)
        #expect(g.transform.scale == 1)
    }

    @Test func cutRaisesTheFloorAndOnlyCropsBelow() throws {
        let g = try ModelAdjustment(cutBottom: 0.05).geometry(min: min, max: max)
        let cropMin = try #require(g.cropMin), cropMax = try #require(g.cropMax)
        #expect(abs(cropMin.y - 0.07) < 1e-12)
        #expect(cropMin.x < min.x && cropMin.z < min.z)
        #expect(cropMax.x > max.x && cropMax.y > max.y && cropMax.z > max.z)
        // Die neue Unterseite liegt nach der Transformation auf y = 0.
        #expect(abs(apply(g, SIMD3(0, 0.07, 0)).y) < 1e-12)
    }

    @Test func scaleAndYawKeepBottomCenterAtOrigin() throws {
        let g = try ModelAdjustment(scale: 1.5, cutBottom: 0.01, yawDegrees: 90).geometry(min: min, max: max)
        let p = apply(g, SIMD3(0, 0.03, 0))
        #expect((p.x * p.x + p.y * p.y + p.z * p.z).squareRoot() < 1e-12)
        // Höhe wächst mit dem Maßstab.
        #expect(abs(apply(g, SIMD3(0, 0.32, 0)).y - 0.29 * 1.5) < 1e-12)
    }

    @Test func yawTurnsXIntoMinusZ() throws {
        let g = try ModelAdjustment(yawDegrees: 90).geometry(min: SIMD3(-1, 0, -1), max: SIMD3(1, 1, 1))
        let p = g.transform.apply(SIMD3(1, 0, 0))
        #expect(abs(p.x) < 1e-12 && abs(p.z + 1) < 1e-12)
    }

    @Test func roomAlignmentIsAppliedBeforeAdjustment() throws {
        // Ausrichtung des ersten Laufs: 2× skalieren und 1 m anheben.
        let base = Similarity(scale: 2, translation: SIMD3(0, 1, 0))
        let g = try ModelAdjustment(scale: 0.5).geometry(min: SIMD3(-1, 0, -1), max: SIMD3(1, 2, 1), base: base)
        // Rohpunkt (0, -0.5, 0) liegt nach der Ausrichtung auf (0, 0, 0) = Boden-Mitte → bleibt im Ursprung.
        let p = g.transform.apply(SIMD3(0, -0.5, 0))
        #expect(abs(p.x) < 1e-12 && abs(p.y) < 1e-12 && abs(p.z) < 1e-12)
        #expect(abs(g.transform.scale - 1) < 1e-12)
    }

    @Test func roomsCannotBeCut() {
        #expect(throws: ModelAdjustment.AdjustmentError.cutNeedsUnalignedModel) {
            try ModelAdjustment(cutBottom: 0.1).geometry(min: SIMD3(-1, 0, -1), max: SIMD3(1, 2, 1),
                                                         base: Similarity(scale: 2))
        }
    }

    @Test func cuttingEverythingIsRejected() {
        #expect(throws: ModelAdjustment.AdjustmentError.cutsEverything) {
            try ModelAdjustment(cutBottom: 0.3).geometry(min: min, max: max)
        }
    }
}

@Suite("Nachbearbeitungsfrist")
struct RefineWindowTests {
    func record(deliveredHoursAgo hours: Double, now: Date) -> ScanRecord {
        var r = ScanRecord(name: "x", kind: .object)
        r.status = .ready
        r.deliveredAt = now.addingTimeInterval(-hours * 3600)
        r.originalHeight = 0.2
        return r
    }

    @Test func refinableWithinThreeDays() {
        let now = Date()
        #expect(record(deliveredHoursAgo: 71, now: now).canRefine(now: now))
        #expect(!record(deliveredHoursAgo: 73, now: now).canRefine(now: now))
    }

    @Test func notRefinableAfterReleaseOrWithoutOriginal() {
        let now = Date()
        var released = record(deliveredHoursAgo: 1, now: now)
        released.released = true
        #expect(!released.canRefine(now: now))
        var noOriginal = record(deliveredHoursAgo: 1, now: now)
        noOriginal.originalHeight = nil
        #expect(!noOriginal.canRefine(now: now))
    }
}

@Suite("Längenangabe")
struct LengthFormattingTests {
    // Regression: Nachbearbeiten zeigte „445.5 cm“ statt „4,46 m“ beim Raum.
    @Test func usesMetresAboveOneMetreAndGermanComma() {
        L10n.$override.withValue("de") {
        #expect(MeasurementFormatting.length(4.455) == "4,46 m")
        #expect(MeasurementFormatting.length(0.114) == "11,4 cm")
        }
    }
}
