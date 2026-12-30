// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd
@testable import ReplicamCore

@Suite("Bewegungs-Coach Raum")
struct RoomMotionCoachTests {
    /// Blick waagerecht unter `degrees` um die Hochachse, Kamera bei `x`.
    func pose(_ degrees: Float, x: Float = 0) -> CameraPose {
        let r = degrees * .pi / 180
        return CameraPose(position: SIMD3(x, 1.4, 0), forward: SIMD3(sin(r), 0, -cos(r)))
    }

    /// Regression: Drehtempo von 40°/s (wie gemessen) muss gemeldet werden.
    @Test func fastTurningIsFlagged() {
        var coach = RoomMotionCoach()
        var last: RoomMotionCoach.Advice?
        for i in 0..<10 { last = coach.observe(pose(Float(i) * 4, x: Float(i) * 0.05), at: Double(i) * 0.1) }
        #expect(last == .turnSlower)
    }

    @Test func calmWalkingStaysQuiet() {
        var coach = RoomMotionCoach()
        for i in 0..<60 {
            // 15°/s und dabei 20 cm/s gehen.
            #expect(coach.observe(pose(Float(i) * 1.5, x: Float(i) * 0.02), at: Double(i) * 0.1) == nil)
        }
    }

    @Test func turningOnTheSpotAsksForStepsUntilWalked() {
        var coach = RoomMotionCoach()
        var advice: RoomMotionCoach.Advice?
        var i = 0
        while i < 80 { advice = coach.observe(pose(Float(i) * 1.5), at: Double(i) * 0.1); i += 1 }  // 120° auf der Stelle
        #expect(advice == .walkAlongWalls)
        // Hinweis bleibt, bis gegangen wurde — dann verschwindet er.
        for step in 0..<10 { advice = coach.observe(pose(120, x: Float(step) * 0.05), at: Double(i + step) * 0.1) }
        #expect(advice == nil)
    }
}
