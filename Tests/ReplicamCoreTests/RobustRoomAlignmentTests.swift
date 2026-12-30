// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd
@testable import ReplicamCore

/// Regression zu einem echten Raumscan: Die Photogrammetrie zerlegte den Raum in Teilstücke,
/// die Ausrichtung über alle Posen scheiterte (Restfehler 0,99) und der Raum blieb gekippt.
@Suite("Raumausrichtung robust")
struct RobustRoomAlignmentTests {
    @Test func syntheticThreePiecesPickTheLargest() throws {
        var pg: [Int: SIMD3<Double>] = [:], arkit: [Int: SIMD3<Double>] = [:]
        let pieces = [(35, Similarity(scale: 2, rotation: simd_quatd(angle: 0.4, axis: [0, 1, 0]), translation: [1, 2, 3])),
                      (17, Similarity(scale: 5, rotation: simd_quatd(angle: 1.9, axis: [1, 0, 0]), translation: [-4, 0, 7])),
                      (6, Similarity(scale: 0.3, rotation: simd_quatd(angle: 2.5, axis: [0, 0, 1]), translation: [9, 9, 9]))]
        var id = 0
        for (count, toPG) in pieces {
            for _ in 0..<count {
                let a = Double(id) * 0.37
                let world = SIMD3(4 * cos(a) + 0.1 * Double(id % 7), 1.3 + 0.2 * sin(3 * a), 6 * sin(a))
                arkit[id] = world
                pg[id] = toPG.apply(world)
                id += 1
            }
        }
        let result = try #require(RoomAlignment.alignment(photogrammetry: pg, arkit: arkit, floorY: 0))
        #expect(result.isReliable)
        #expect(result.inliers == 35)
        #expect(abs(result.transform.scale - 0.5) < 1e-6)
    }

    @Test func singleOutlierIsNotReportedAsPartial() throws {
        var pg: [Int: SIMD3<Double>] = [:], arkit: [Int: SIMD3<Double>] = [:]
        for i in 0..<40 {
            let a = Double(i) * 0.3
            arkit[i] = SIMD3(3 * cos(a), 1.4 + 0.1 * sin(2 * a), 4 * sin(a))
            pg[i] = arkit[i]! * 0.5
        }
        pg[7] = [50, 50, 50]
        let result = try #require(RoomAlignment.alignment(photogrammetry: pg, arkit: arkit, floorY: 0))
        #expect(result.isReliable)
        #expect(result.inliers == 39)
        #expect(!result.isPartial)
    }

    @Test func pureNoiseStaysUnreliable() throws {
        var pg: [Int: SIMD3<Double>] = [:], arkit: [Int: SIMD3<Double>] = [:]
        var rng = SplitMix64(seed: 7)
        func r() -> Double { Double(rng.next() % 10_000) / 1000 }
        for i in 0..<40 { pg[i] = [r(), r(), r()]; arkit[i] = [r(), r(), r()] }
        let result = try #require(RoomAlignment.alignment(photogrammetry: pg, arkit: arkit, floorY: 0))
        #expect(!result.isReliable)
        // Regression: ohne stimmige Teilmenge stand im Log „40 von 40 passend“.
        #expect(result.inliers == 0)
    }

    @Test func sameInputSameResult() throws {
        var pg: [Int: SIMD3<Double>] = [:], arkit: [Int: SIMD3<Double>] = [:]
        for i in 0..<60 {
            let a = Double(i) * 0.3
            arkit[i] = SIMD3(3 * cos(a), 1.4 + 0.1 * sin(2 * a), 4 * sin(a))
            // Zwei Teilstücke mit eigenem Maßstab.
            pg[i] = i < 40 ? arkit[i]! * 0.5 : arkit[i]! * 3 + [7, 1, 2]
        }
        let a = RoomAlignment.alignment(photogrammetry: pg, arkit: arkit, floorY: 0)
        let b = RoomAlignment.alignment(photogrammetry: pg, arkit: arkit, floorY: 0)
        #expect(a == b)
    }
}
