// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd
@testable import ReplicamCore

@Suite("Unschärfe-Vorhersage und Einschwingen")
struct MotionBlurTests {
    /// Kamera bei `x` (Meter), um `degrees` um die Hochachse gedreht.
    func sample(_ t: Double, degrees: Float = 0, x: Float = 0, z: Float = 0) -> MotionBlur.Sample {
        var m = simd_float4x4(simd_quatf(angle: degrees * .pi / 180, axis: SIMD3(0, 1, 0)))
        m.columns.3 = SIMD4(x, 1.4, z, 1)
        return MotionBlur.Sample(timestamp: t, transform: m)
    }

    @Test func rotationBlurFollowsFormula() throws {
        // 30°/s, 1/60 s, fx 1500 → 1500 · 0,5236 · 0,01667 ≈ 13,1 px
        let px = try #require(MotionBlur.predictedPixels(from: sample(0), to: sample(0.1, degrees: 3),
                                                         exposure: 1.0 / 60, focalLengthPx: 1500))
        #expect(abs(px - 13.09) < 0.1)
    }

    @Test func sidewaysWalkingBlursButWalkingForwardDoesNot() throws {
        // Blick entlang −Z. 1 m/s seitlich bei 2 m Abstand → 1500 · 0,5 · 1/60 = 12,5 px.
        let sideways = try #require(MotionBlur.predictedPixels(from: sample(0), to: sample(0.1, x: 0.1),
                                                               exposure: 1.0 / 60, focalLengthPx: 1500))
        #expect(abs(sideways - 12.5) < 0.1)
        let forward = try #require(MotionBlur.predictedPixels(from: sample(0), to: sample(0.1, z: -0.1),
                                                              exposure: 1.0 / 60, focalLengthPx: 1500))
        #expect(forward < 0.01)
    }

    /// Regression zum Scan: ein Schwenk, den der Coach (30°/s) noch durchlässt,
    /// verwischt bei langer Belichtung im dunklen Raum trotzdem — genau das soll gemeldet werden.
    @Test func calmTurnInDarkRoomStillWarns() throws {
        let px = try #require(MotionBlur.predictedPixels(from: sample(0), to: sample(0.1, degrees: 2.5),
                                                         exposure: 1.0 / 25, focalLengthPx: 1500))
        #expect(MotionBlur.isWarning(px, wasWarning: false))
        #expect(!MotionBlur.rejects(px))
    }

    @Test func staleOrMissingDataPredictsNothing() {
        #expect(MotionBlur.predictedPixels(from: sample(0), to: sample(1, degrees: 90),
                                           exposure: 1.0 / 60, focalLengthPx: 1500) == nil)
        #expect(MotionBlur.predictedPixels(from: sample(0), to: sample(0),
                                           exposure: 1.0 / 60, focalLengthPx: 1500) == nil)
        #expect(!MotionBlur.rejects(nil))
        #expect(MotionBlur.isWarning(nil, wasWarning: true))
        #expect(!MotionBlur.isWarning(nil, wasWarning: false))
    }

    @Test func warningHasHysteresis() {
        #expect(!MotionBlur.isWarning(20, wasWarning: false))  // unter Einschaltschwelle
        #expect(MotionBlur.isWarning(25, wasWarning: false))
        #expect(MotionBlur.isWarning(20, wasWarning: true))    // bleibt bis unter 16
        #expect(!MotionBlur.isWarning(15, wasWarning: true))
    }

    @Test func onlyViolentMotionIsRejected() throws {
        let px = try #require(MotionBlur.predictedPixels(from: sample(0), to: sample(0.1, degrees: 20),
                                                         exposure: 1.0 / 60, focalLengthPx: 1500))
        #expect(MotionBlur.rejects(px))  // 200°/s
    }

    // MARK: Einschwingen

    @Test func settlesAfterHalfSecondOfNormalTracking() {
        var gate = TrackingSettle()
        var r: Bool
        r = gate.observe(sample(0.0), trackingNormal: true); #expect(!r)
        r = gate.observe(sample(0.3), trackingNormal: true); #expect(!r)
        r = gate.observe(sample(0.5), trackingNormal: true); #expect(r)
    }

    @Test func trackingLossRestartsSettling() {
        var gate = TrackingSettle()
        var r: Bool
        for t in stride(from: 0.0, through: 0.6, by: 0.1) { gate.observe(sample(t), trackingNormal: true) }
        #expect(gate.isSettled)
        r = gate.observe(sample(0.7), trackingNormal: false); #expect(!r)
        r = gate.observe(sample(0.8), trackingNormal: true); #expect(!r)
        r = gate.observe(sample(1.1), trackingNormal: true); #expect(!r)  // erst 0,3 s wieder normal
        r = gate.observe(sample(1.4), trackingNormal: true); #expect(r)
    }

    /// Ein Pose-Sprung von 20 m (SpAItials Messung) ist keine Handbewegung → neu einschwingen.
    @Test func poseJumpRestartsSettling() {
        var gate = TrackingSettle()
        var r: Bool
        for t in stride(from: 0.0, through: 0.6, by: 0.1) { gate.observe(sample(t), trackingNormal: true) }
        r = gate.observe(sample(0.7, x: 20), trackingNormal: true); #expect(!r)
        r = gate.observe(sample(0.8, x: 20), trackingNormal: true); #expect(!r)
        r = gate.observe(sample(1.3, x: 20), trackingNormal: true); #expect(r)
    }

    @Test func frameGapRestartsSettling() {
        var gate = TrackingSettle()
        var r: Bool
        for t in stride(from: 0.0, through: 0.6, by: 0.1) { gate.observe(sample(t), trackingNormal: true) }
        r = gate.observe(sample(2.0), trackingNormal: true); #expect(!r)
    }
}
