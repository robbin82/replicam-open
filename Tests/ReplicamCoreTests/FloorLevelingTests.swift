// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd
@testable import ReplicamCore

@Suite("Boden waagerecht legen")
struct FloorLevelingTests {
    /// Rechteck aus 2×n×n Dreiecken in der Ebene y = 0 von (x0, z0) bis (x1, z1), Normale ±y.
    static func patch(_ x0: Float, _ z0: Float, _ x1: Float, _ z1: Float, y: Float,
                      up: Bool = true, steps: Int = 4) -> TriangleMesh {
        var m = TriangleMesh()
        for i in 0...steps {
            for j in 0...steps {
                let x = x0 + (x1 - x0) * Float(i) / Float(steps)
                let z = z0 + (z1 - z0) * Float(j) / Float(steps)
                m.positions.append(SIMD3(x, y, z))
            }
        }
        let row = UInt32(steps + 1)
        for i in 0..<UInt32(steps) {
            for j in 0..<UInt32(steps) {
                let a = i * row + j, b = a + row, c = a + 1, d = b + 1
                // (a, c, b) zeigt bei wachsendem z nach +y.
                m.triangles += up ? [SIMD3(a, c, b), SIMD3(c, d, b)] : [SIMD3(a, b, c), SIMD3(c, b, d)]
            }
        }
        return m
    }

    static func merge(_ parts: [TriangleMesh]) -> TriangleMesh {
        var m = TriangleMesh()
        for p in parts {
            let base = UInt32(m.positions.count)
            m.positions += p.positions
            m.triangles += p.triangles.map { $0 &+ SIMD3(repeating: base) }
        }
        return m
    }

    static func transformed(_ mesh: TriangleMesh, by s: Similarity) -> TriangleMesh {
        var m = mesh
        m.positions = mesh.positions.map { SIMD3<Float>(s.apply(SIMD3<Double>($0))) }
        return m
    }

    /// Wohnzimmer: Boden 4 × 5 m, Tisch, Decke, ein Ausreißer unter dem Boden.
    static let room = merge([
        patch(0, 0, 4, 5, y: 0),
        patch(1, 1, 2.5, 2, y: 0.75),
        patch(0, 0, 4, 5, y: 2.6, up: false),
        patch(2, 2, 2.2, 2.2, y: -0.4),
    ])

    @Test func levelsATiltedShiftedFloor() throws {
        let skew = Similarity(rotation: simd_quatd(angle: 3 * .pi / 180, axis: simd_normalize(SIMD3(1, 0, 0.5))),
                              translation: SIMD3(5, 1.2, -3))
        let scanned = Self.transformed(Self.room, by: skew)
        let result = try #require(FloorLeveling.level(scanned))
        #expect(abs(result.tiltDegrees - 3) < 0.05)
        #expect(abs(result.floorArea - 20) < 0.01)
        let leveled = Self.transformed(scanned, by: result.transform)
        // Alle Bodenpunkte (die ersten 25) auf y = 0, Tischplatte wieder 75 cm darüber.
        for p in leveled.positions.prefix(25) { #expect(abs(p.y) < 1e-4) }
        #expect(abs(leveled.positions[25].y - 0.75) < 1e-4)
        // Bodenmitte über dem Ursprung.
        let floor = leveled.positions.prefix(25)
        let mid = floor.reduce(SIMD3<Float>.zero, +) / Float(floor.count)
        #expect(abs(mid.x) < 1e-4 && abs(mid.z) < 1e-4)
    }

    @Test func prefersTheLowestLargeSurfaceOverAnyBiggerFurniture() throws {
        // Viel verstellter Boden: Bett (3 m²) hat mehr sichtbare Fläche als der Boden (2 m²).
        let mesh = Self.merge([Self.patch(0, 0, 2, 1, y: 0.1), Self.patch(0, 2, 2, 3.5, y: 0.6)])
        let result = try #require(FloorLeveling.level(mesh))
        #expect(abs(result.transform.apply(SIMD3(1, 0.1, 0.5)).y) < 1e-6)
    }

    @Test func smallSpeckBelowTheFloorDoesNotCount() throws {
        let result = try #require(FloorLeveling.level(Self.room))
        #expect(abs(result.transform.apply(SIMD3(1, 0, 1)).y) < 1e-6)
        #expect(result.tiltDegrees < 1e-6)
    }

    /// Regression: Im Vorschaumodell zeigten fast alle Bodendreiecke nach unten — Boden nicht gefunden.
    @Test func findsAFloorWhoseTrianglesPointDown() throws {
        let tilt = Similarity(rotation: simd_quatd(angle: 5 * .pi / 180, axis: SIMD3(0, 0, 1)))
        let mesh = Self.transformed(Self.merge([Self.patch(0, 0, 4, 5, y: 0, up: false),
                                                Self.patch(0, 0, 4, 5, y: 2.6, up: false)]), by: tilt)
        let result = try #require(FloorLeveling.level(mesh))
        #expect(abs(result.tiltDegrees - 5) < 0.05)
        #expect(abs(result.floorArea - 20) < 0.01)
    }

    /// Regression: Ein Raum kam um ~90° gekippt aus der Station, ohne dass es jemand merkte.
    @Test func finalCheckFlagsTippedOrTiltedRooms() {
        L10n.$override.withValue("de") {
        #expect(FloorLeveling.verdict(Self.room) == nil)
        let tipped = Self.transformed(Self.room, by: Similarity(rotation: simd_quatd(angle: .pi / 2, axis: SIMD3(1, 0, 0))))
        #expect(FloorLeveling.verdict(tipped)?.contains("gekippt") == true)
        let tilted = Self.transformed(Self.room, by: Similarity(rotation: simd_quatd(angle: 8 * .pi / 180, axis: SIMD3(1, 0, 0))))
        #expect(FloorLeveling.verdict(tilted)?.contains("8°") == true)
        // Großer Raum gekippt: Eine Wand liegt waagerecht unten, verräterisch ist die Höhe.
        let wallDown = Self.merge([Self.patch(0, 0, 9, 3, y: 0), Self.patch(0, 0, 0.3, 0.3, y: 8.5)])
        #expect(FloorLeveling.verdict(wallDown)?.contains("gekippt") == true)
        }
    }

    @Test func noFloorNoLeveling() {
        var wall = Self.patch(0, 0, 4, 3, y: 0)  // senkrecht gestellt: nur Wand
        wall.positions = wall.positions.map { SIMD3($0.x, $0.z, 0) }
        #expect(FloorLeveling.level(wall) == nil)
        #expect(FloorLeveling.level(Self.patch(0, 0, 0.5, 0.5, y: 0)) == nil)            // zu klein
        #expect(FloorLeveling.level(TriangleMesh()) == nil)
    }
}
