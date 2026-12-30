// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Sagt die Bewegungsunschärfe eines Kamerabildes voraus, **bevor** es gespeichert wird:
/// aus Drehrate, Seitwärtstempo, Belichtungszeit und Brennweite.
///
/// Ergänzt die Schärfemessung am fertigen Bild (`ImageQuality`): Die sieht erst hinterher,
/// was schon verwischt ist, und bei langer Belichtung (dunkler Raum) verwischt auch ein
/// Schwenk, den `RoomMotionCoach` noch für ruhig hält.
///
/// Formel und Schwellen nach SpAItials offener Aufnahme-App (MIT-0,
/// github.com/spaitial-ai/spaitial-capture-prototype, `CaptureQualityMonitor`,
/// `CaptureFrameQualityGate`, `CaptureGuidanceArbiter`, Stand 10.11.2026), dort an echten Scans
/// eingestellt — für Replicam an eigenen Scans noch nachzumessen.
/// Anlass: Raumscan, 25 m in 68 s, 9 Bilder verwackelt aussortiert.
public enum MotionBlur {
    public struct Policy: Sendable, Equatable {
        /// Ab hier „langsamer“ anzeigen (Pixel im Videobild, fx ≈ 1500).
        public var warnEntryPx: Float = 24
        /// Erst darunter verschwindet der Hinweis wieder — sonst flackert er.
        public var warnExitPx: Float = 16
        /// Darüber wird das Bild gar nicht erst gespeichert (≈ 145°/s Schwenk bei 1/60 s).
        public var rejectPx: Float = 64
        /// Angenommener Abstand zur Szene für den Anteil aus Seitwärtsbewegung.
        public var nominalSceneDepth: Float = 2
        /// Ältere Bewegungsdaten sagen nichts mehr über das aktuelle Bild.
        public var maxSampleAge: TimeInterval = 0.3

        public static let standard = Policy()
        public init() {}
    }

    /// Eine Kamerapose mit Zeitstempel (ARKit: `camera.transform`, Kamera→Welt, Blick entlang −Z).
    public struct Sample: Sendable, Equatable {
        public var timestamp: TimeInterval
        public var transform: simd_float4x4
        public init(timestamp: TimeInterval, transform: simd_float4x4) {
            self.timestamp = timestamp
            self.transform = transform
        }
    }

    /// Vorhergesagte Unschärfe in Pixeln, `nil` ohne verwertbare Bewegungsdaten
    /// (gleicher oder zu alter Zeitstempel) — dann wird nichts unterstellt.
    public static func predictedPixels(from previous: Sample, to current: Sample,
                                       exposure: TimeInterval, focalLengthPx: Float,
                                       policy: Policy = .standard) -> Float? {
        let dt = current.timestamp - previous.timestamp
        guard dt > 0, dt <= policy.maxSampleAge, exposure > 0, focalLengthPx > 0 else { return nil }
        let angularSpeed = rotationRadians(from: previous.transform, to: current.transform) / Float(dt)
        let velocity = (position(current.transform) - position(previous.transform)) / Float(dt)
        let forward = -simd_normalize(SIMD3(current.transform.columns.2.x, current.transform.columns.2.y,
                                            current.transform.columns.2.z))
        let lateral = velocity - simd_dot(velocity, forward) * forward
        let exposureSeconds = Float(exposure)
        return focalLengthPx * angularSpeed * exposureSeconds
            + focalLengthPx * simd_length(lateral) / policy.nominalSceneDepth * exposureSeconds
    }

    /// Hinweis mit Hysterese: an ab `warnEntryPx`, aus erst unter `warnExitPx`.
    /// Ohne Vorhersage bleibt der bisherige Zustand.
    public static func isWarning(_ pixels: Float?, wasWarning: Bool, policy: Policy = .standard) -> Bool {
        guard let pixels else { return wasWarning }
        return pixels > (wasWarning ? policy.warnExitPx : policy.warnEntryPx)
    }

    /// Nur sichere Fälle verwerfen; ohne Vorhersage wird nie verworfen.
    public static func rejects(_ pixels: Float?, policy: Policy = .standard) -> Bool {
        guard let pixels else { return false }
        return pixels > policy.rejectPx
    }

    static func position(_ t: simd_float4x4) -> SIMD3<Float> {
        SIMD3(t.columns.3.x, t.columns.3.y, t.columns.3.z)
    }

    /// Drehwinkel zwischen zwei Posen (Winkel von R_aᵀ·R_b).
    static func rotationRadians(from a: simd_float4x4, to b: simd_float4x4) -> Float {
        let relative = rotation(a).transpose * rotation(b)
        let trace = relative.columns.0.x + relative.columns.1.y + relative.columns.2.z
        return acos(simd_clamp((trace - 1) / 2, -1, 1))
    }

    static func rotation(_ t: simd_float4x4) -> simd_float3x3 {
        simd_float3x3(SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z),
                      SIMD3(t.columns.1.x, t.columns.1.y, t.columns.1.z),
                      SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z))
    }
}

/// Lässt erst Bilder zu, wenn ARKit-Tracking eine Weile ununterbrochen `.normal` ist.
///
/// ARKit meldet nach einer Unterbrechung schon `.normal`, während die Pose noch falsch ist —
/// in SpAItials Messung lag das erste Bild danach 19,5 m bzw. 28,7 m daneben, 0,15–0,3 s später
/// stimmte es wieder (MIT-0, `CaptureTrackingSettleGate`). Ein solches Bild verdirbt die
/// Ausrichtung des Raums auf dem Mac. Auch ein Pose-Sprung, den keine Hand schafft, startet
/// das Einschwingen neu.
public struct TrackingSettle: Sendable {
    public struct Policy: Sendable, Equatable {
        public var settleSeconds: TimeInterval = 0.5
        /// Längere Lücke zwischen Bildern: über die Pose ist dazwischen nichts bekannt.
        public var maxFrameGap: TimeInterval = 0.5
        public var maxLinearSpeed: Float = 5
        public var maxAngularSpeedDegrees: Float = 720

        public static let standard = Policy()
        public init() {}
    }

    public let policy: Policy
    public private(set) var isSettled = false
    private var windowStart: TimeInterval?
    private var last: MotionBlur.Sample?

    public init(policy: Policy = .standard) { self.policy = policy }

    /// Jedes Kamerabild hineingeben; `true` = Bilder dürfen gespeichert werden.
    @discardableResult
    public mutating func observe(_ sample: MotionBlur.Sample, trackingNormal: Bool) -> Bool {
        defer { last = sample }
        guard trackingNormal else { return restart() }
        if let last, isDiscontinuous(from: last, to: sample) { _ = restart() }
        let start = windowStart ?? sample.timestamp
        windowStart = start
        if sample.timestamp - start >= policy.settleSeconds { isSettled = true }
        return isSettled
    }

    private func isDiscontinuous(from a: MotionBlur.Sample, to b: MotionBlur.Sample) -> Bool {
        let dt = b.timestamp - a.timestamp
        if dt > policy.maxFrameGap { return true }
        guard dt > 0 else { return false }
        let speed = simd_distance(MotionBlur.position(a.transform), MotionBlur.position(b.transform)) / Float(dt)
        let turn = MotionBlur.rotationRadians(from: a.transform, to: b.transform) * 180 / .pi / Float(dt)
        return speed > policy.maxLinearSpeed || turn > policy.maxAngularSpeedDegrees
    }

    private mutating func restart() -> Bool {
        isSettled = false
        windowStart = nil
        return false
    }
}
