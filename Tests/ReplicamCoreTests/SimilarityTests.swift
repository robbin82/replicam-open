// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd
@testable import ReplicamCore

@Suite("Ähnlichkeitstransformation")
struct SimilarityTests {
    let points: [SIMD3<Double>] = [
        [0, 0, 0], [1, 0, 0], [0, 2, 0], [0, 0, 3], [1, 1, 1], [-2, 0.5, 1], [0.3, -1, 2],
    ]

    func close(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tol: Double = 1e-9) -> Bool {
        simd_length(a - b) < tol
    }

    @Test func recoversScaleRotationAndTranslation() throws {
        let truth = Similarity(scale: 2.5, rotation: simd_quatd(angle: 1.1, axis: simd_normalize(SIMD3(1, 2, -0.5))),
                               translation: SIMD3(3, -1, 0.25))
        let est = try #require(Similarity.estimate(from: points, to: points.map(truth.apply)))
        #expect(abs(est.scale - 2.5) < 1e-9)
        for p in points { #expect(close(est.apply(p), truth.apply(p))) }
    }

    @Test func toleratesNoise() throws {
        let truth = Similarity(scale: 0.7, rotation: simd_quatd(angle: -2.0, axis: SIMD3(0, 1, 0)), translation: SIMD3(1, 2, 3))
        let noisy = points.enumerated().map { i, p in truth.apply(p) + SIMD3(repeating: (i % 2 == 0 ? 1 : -1) * 0.001) }
        let est = try #require(Similarity.estimate(from: points, to: noisy))
        #expect(abs(est.scale - 0.7) < 0.01)
        for p in points { #expect(close(est.apply(p), truth.apply(p), 0.01)) }
    }

    @Test func turnsATiltedRoomUpright() throws {
        // Photogrammetrie-Rohsystem um 30° gekippt; ARKit kennt die echte Senkrechte.
        let tilt = Similarity(rotation: simd_quatd(angle: .pi / 6, axis: SIMD3(1, 0, 0)))
        let raw = points.map(tilt.apply)
        let est = try #require(Similarity.estimate(from: raw, to: points))
        #expect(close(est.rotation.act(tilt.rotation.act(SIMD3(0, 1, 0))), SIMD3(0, 1, 0)))
    }

    @Test func degenerateInputGivesNil() {
        #expect(Similarity.estimate(from: [.zero, .zero, .zero], to: points.prefix(3).map { $0 }) == nil)
        #expect(Similarity.estimate(from: Array(points.prefix(2)), to: Array(points.prefix(2))) == nil)
    }

    @Test func compositionMatchesSequentialApplication() {
        let a = Similarity(scale: 2, rotation: simd_quatd(angle: 0.4, axis: SIMD3(0, 0, 1)), translation: SIMD3(1, 0, 0))
        let b = Similarity(scale: 0.5, rotation: simd_quatd(angle: -1, axis: SIMD3(0, 1, 0)), translation: SIMD3(0, 2, 0))
        for p in points { #expect(close(a.then(b).apply(p), b.apply(a.apply(p)))) }
    }

    @Test func survivesCodable() throws {
        let a = Similarity(scale: 1.5, rotation: simd_quatd(angle: 0.3, axis: SIMD3(0, 1, 0)), translation: SIMD3(1, 2, 3))
        let back = try JSONDecoder().decode(Similarity.self, from: JSONEncoder().encode(a))
        #expect(back == a)
    }
}

@Suite("Raumausrichtung")
struct RoomAlignmentTests {
    @Test func alignsTiltedUnscaledRoomToArkitWithFloorAtZero() throws {
        // ARKit-Welt: Kamera geht im Kreis in 1,5 m Höhe, Boden bei y = −0,2.
        var arkit: [Int: SIMD3<Double>] = [:]
        for i in 0..<12 {
            let a = Double(i) / 12 * 2 * .pi
            arkit[i] = SIMD3(2 + cos(a), 1.3 + 0.1 * sin(3 * a), 5 + sin(a))
        }
        // Photogrammetrie: dieselben Punkte, gekippt und auf ein Drittel verkleinert.
        let raw = Similarity(scale: 1.0 / 3, rotation: simd_quatd(angle: 0.7, axis: simd_normalize(SIMD3(1, 0, 1))),
                             translation: SIMD3(9, 9, 9))
        let pg = arkit.mapValues { raw.apply($0) }
        let result = try #require(RoomAlignment.alignment(photogrammetry: pg, arkit: arkit, floorY: -0.2))
        #expect(result.isReliable)
        let align = result.transform
        #expect(abs(align.scale - 3) < 1e-6)
        // Ein Punkt auf dem ARKit-Boden unter der Raummitte landet im Ursprung.
        let floorCenter = raw.apply(SIMD3(2, -0.2, 5))
        let p = align.apply(floorCenter)
        #expect(simd_length(p) < 1e-6)
    }

    @Test func fallsBackToCameraHeightWithoutFloor() throws {
        let arkit: [Int: SIMD3<Double>] = [0: [0, 1.5, 0], 1: [1, 1.4, 0], 2: [0, 1.6, 1], 3: [1, 1.5, 1]]
        let align = try #require(RoomAlignment.alignment(photogrammetry: arkit, arkit: arkit, floorY: nil)).transform
        #expect(abs(align.apply(SIMD3(0.5, 0.1, 0.5)).y) < 1e-9) // 1,4 − 1,3
    }

    @Test func picksTheMatchingPoseConventionForWorldToCameraPoses() throws {
        var arkit: [Int: SIMD3<Double>] = [:]
        var poses: [Int: (rotation: simd_quatd, translation: SIMD3<Double>)] = [:]
        for i in 0..<10 {
            let a = Double(i) / 10 * 2 * .pi
            let c = SIMD3(cos(a) * 2, 1.4, sin(a) * 2)
            arkit[i] = c
            // Kamera schaut zur Mitte; Pose als Welt→Kamera gespeichert: t = −R·c.
            let r = simd_quatd(angle: a + 0.3, axis: SIMD3(0, 1, 0))
            poses[i] = (r, -r.act(c))
        }
        let result = try #require(RoomAlignment.alignment(poses: poses, arkit: arkit, floorY: 0))
        #expect(result.residual < 1e-9)
        #expect(abs(result.transform.scale - 1) < 1e-9)
    }

    @Test func readsCameraPositionFromColumnMajorPose() {
        var t = [Float](repeating: 0, count: 16)
        t[0] = 1; t[5] = 1; t[10] = 1; t[15] = 1
        t[12] = 1; t[13] = 2; t[14] = 3
        let meta = FrameMeta(gravity: [0, -1, 0], transform: t, intrinsics: [1, 1, 0, 0], imageWidth: 1, imageHeight: 1, timestamp: 0)
        #expect(RoomAlignment.cameraPosition(meta) == SIMD3(1, 2, 3))
    }

    /// Regression: Die Schwerkraft ging im ARKit-Kamerasystem an die Photogrammetrie,
    /// die das Gerätesystem erwartet — der Raum vom 09.11. lag auf der Seite (13 m „hoch“).
    /// Werte aus Bild 0 dieses Scans, iPhone hochkant: Im Gerätesystem muss −y unten sein.
    @Test func gravityGoesToDeviceFrame() throws {
        let meta = FrameMeta(gravity: [0.9982, -0.0084, -0.0595], transform: [], intrinsics: [],
                             imageWidth: 4032, imageHeight: 3024, timestamp: 0)
        let g = try #require(meta.deviceGravity)
        #expect(abs(g.x - -0.0084) < 1e-9 && abs(g.y - -0.9982) < 1e-9 && abs(g.z - -0.0595) < 1e-9)
        let turntable = FrameMeta(gravity: [], transform: [], intrinsics: [], imageWidth: 1, imageHeight: 1, timestamp: 0)
        #expect(turntable.deviceGravity == nil)
    }
}
