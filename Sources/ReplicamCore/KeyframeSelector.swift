// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Kamerapose zum Zeitpunkt eines Bildes (Weltkoordinaten, Meter).
public struct CameraPose: Sendable, Equatable, Codable {
    public var position: SIMD3<Float>
    /// Blickrichtung, normiert.
    public var forward: SIMD3<Float>

    public init(position: SIMD3<Float>, forward: SIMD3<Float>) {
        self.position = position
        self.forward = simd_normalize(forward)
    }

    /// Winkel zwischen zwei Blickrichtungen in Grad.
    public func angle(to other: CameraPose) -> Float {
        let c = simd_clamp(simd_dot(forward, other.forward), -1, 1)
        return acos(c) * 180 / .pi
    }
}

/// Entscheidet bei der Raumaufnahme, welches Kamerabild als Photogrammetrie-Bild
/// gespeichert wird. Ziel: genug Überlappung (≈ 70–80 %) bei möglichst wenig
/// redundanten Bildern — jedes Bild kostet Rechenzeit auf dem Mac.
public struct KeyframeSelector: Sendable {
    public struct Policy: Sendable, Equatable {
        /// Mindestbewegung, bevor ein neues Bild lohnt.
        public var minTranslation: Float
        /// Mindestdrehung in Grad.
        public var minRotationDegrees: Float
        /// Bilder unter dieser Schärfe werden verworfen (gleiche Skala wie `QualityMetrics.sharpness`).
        public var minSharpness: Double
        /// Höchstzahl Bilder — Grenze der Photogrammetrie und des Speichers.
        public var maxFrames: Int

        public static let room = Policy(minTranslation: 0.25, minRotationDegrees: 12,
                                        minSharpness: CaptureAdvisor.Threshold.blurry, maxFrames: 600)

        public init(minTranslation: Float, minRotationDegrees: Float, minSharpness: Double, maxFrames: Int) {
            self.minTranslation = minTranslation
            self.minRotationDegrees = minRotationDegrees
            self.minSharpness = minSharpness
            self.maxFrames = maxFrames
        }
    }

    public enum Decision: Equatable, Sendable {
        case keep
        case skipRedundant
        case skipBlurry
        case skipLimitReached
    }

    public let policy: Policy
    public private(set) var kept: [CameraPose] = []

    public init(policy: Policy = .room) { self.policy = policy }

    /// Prüft gegen *alle* bisher gespeicherten Posen, nicht nur die letzte —
    /// wer zurückgeht, soll keine Doppelbilder erzeugen.
    public func evaluate(pose: CameraPose, sharpness: Double) -> Decision {
        if kept.count >= policy.maxFrames { return .skipLimitReached }
        if sharpness < policy.minSharpness { return .skipBlurry }
        let isNovel = kept.allSatisfy { previous in
            simd_distance(previous.position, pose.position) >= policy.minTranslation
                || previous.angle(to: pose) >= policy.minRotationDegrees
        }
        return isNovel ? .keep : .skipRedundant
    }

    /// Wertet aus und merkt sich die Pose, falls sie behalten wird.
    public mutating func offer(pose: CameraPose, sharpness: Double) -> Decision {
        let decision = evaluate(pose: pose, sharpness: sharpness)
        if decision == .keep { kept.append(pose) }
        return decision
    }
}
