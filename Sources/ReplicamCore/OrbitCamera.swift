// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Kamera der 3D-Ansicht: kreist mit fester Hochachse um einen Zielpunkt („Turntable“-Steuerung
/// wie in Blender, Polycam, Matterport). Wischen links/rechts dreht um die Senkrechte, hoch/runter
/// neigt — nur in Grenzen, damit man nie unter den Boden oder über Kopf gerät. Zoomen ebenfalls
/// begrenzt, damit das Modell nicht verloren geht.
public struct OrbitCamera: Sendable, Equatable {
    public var target: SIMD3<Double>
    /// Drehung um die Senkrechte (Bogenmaß).
    public var yaw: Double
    /// Blickwinkel von oben (Bogenmaß): 0 = waagerecht, π/2 = senkrecht von oben.
    public var pitch: Double
    public var distance: Double
    public let pitchRange: ClosedRange<Double>
    public let distanceRange: ClosedRange<Double>

    /// Objekt: rundum, auch leicht von unten; Start schräg von vorne oben.
    public static func object(size: Double, center: SIMD3<Double>) -> OrbitCamera {
        let d = Swift.max(size, 0.01)
        return OrbitCamera(target: center, yaw: .pi / 6, pitch: .pi / 9, distance: d * 2,
                           pitchRange: (-.pi / 3)...(.pi / 2 - 0.01), distanceRange: (d * 0.6)...(d * 6))
    }

    /// Raum: „Puppenhaus“ von schräg oben, nie unter den Boden; bis senkrecht von oben (Grundriss).
    public static func room(size: Double, center: SIMD3<Double>) -> OrbitCamera {
        let d = Swift.max(size, 0.5)
        return OrbitCamera(target: center, yaw: .pi / 6, pitch: .pi / 4, distance: d * 1.4,
                           pitchRange: (.pi / 12)...(.pi / 2 - 0.001), distanceRange: (d * 0.3)...(d * 3))
    }

    /// Wischen in Punkten; `sensitivity` Bogenmaß pro Punkt.
    public mutating func drag(dx: Double, dy: Double, sensitivity: Double = 0.008) {
        yaw -= dx * sensitivity
        pitch = (pitch + dy * sensitivity).clamped(to: pitchRange)
    }

    /// Zwei-Finger-Zoom: `factor` > 1 heranholen.
    public mutating func zoom(by factor: Double) {
        guard factor > 0, factor.isFinite else { return }
        distance = (distance / factor).clamped(to: distanceRange)
    }

    /// Senkrecht von oben — Grundriss.
    public mutating func topView() {
        pitch = pitchRange.upperBound
    }

    /// Position der Kamera.
    public var eye: SIMD3<Double> {
        let horizontal = distance * cos(pitch)
        return target + SIMD3(horizontal * sin(yaw), distance * sin(pitch), horizontal * cos(yaw))
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
