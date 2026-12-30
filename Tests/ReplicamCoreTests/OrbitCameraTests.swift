// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
import simd
@testable import ReplicamCore

@Suite("3D-Ansicht")
struct OrbitCameraTests {
    @Test func roomViewNeverGoesBelowTheFloor() {
        var cam = OrbitCamera.room(size: 5, center: SIMD3(0, 1, 0))
        cam.drag(dx: 0, dy: -10_000)
        #expect(cam.pitch == cam.pitchRange.lowerBound)
        #expect(cam.eye.y > cam.target.y)
    }

    @Test func dragsDoNotFlipOverTheTop() {
        var cam = OrbitCamera.object(size: 0.3, center: .zero)
        cam.drag(dx: 0, dy: 10_000)
        #expect(cam.pitch < .pi / 2)
    }

    @Test func horizontalDragOnlyTurnsAroundTheVertical() {
        var cam = OrbitCamera.object(size: 0.3, center: .zero)
        let before = cam
        cam.drag(dx: 120, dy: 0)
        #expect(cam.pitch == before.pitch && cam.distance == before.distance)
        #expect(abs(cam.eye.y - before.eye.y) < 1e-12)  // Höhe bleibt
        #expect(abs(simd_length(cam.eye) - simd_length(before.eye)) < 1e-12)
    }

    @Test func zoomIsLimited() {
        var cam = OrbitCamera.room(size: 4, center: .zero)
        cam.zoom(by: 1000)
        #expect(cam.distance == cam.distanceRange.lowerBound)
        cam.zoom(by: 0.0001)
        #expect(cam.distance == cam.distanceRange.upperBound)
        cam.zoom(by: 0)  // ungültig: nichts passiert
        #expect(cam.distance == cam.distanceRange.upperBound)
    }

    @Test func topViewLooksStraightDown() {
        var cam = OrbitCamera.room(size: 4, center: SIMD3(1, 0, 2))
        cam.topView()
        #expect(abs(cam.eye.x - 1) < 0.01 && abs(cam.eye.z - 2) < 0.01)
        #expect(abs(cam.eye.y - cam.distance) < cam.distance * 1e-5)  // Restwinkel 0,001 rad gegen Blickrichtungs-Singularität
    }
}
