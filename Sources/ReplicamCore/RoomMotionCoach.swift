// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Live-Hinweise zur Bewegung bei der Raumaufnahme.
///
/// Gemessen am Raumscan (136 Bilder in 81 s): Drehtempo im Median 23°/s, in
/// Spitzen 41–156°/s. Das hochaufgelöste Foto kommt rund eine halbe Sekunde nach der
/// Entscheidung — bei schnellem Schwenk ist es dann verwischt oder die Überlappung reißt, und
/// die Photogrammetrie verbindet den Rundgang mal, mal nicht (7 bzw. 55 Bilder übersprungen).
/// Dazu kurze Phasen, in denen nur gedreht und kaum gegangen wurde: ohne Versatz keine Tiefe.
public struct RoomMotionCoach: Sendable {
    public enum Advice: Equatable, Sendable {
        case turnSlower
        case walkAlongWalls

        public var message: String {
            switch self {
            case .turnSlower: L("Langsamer drehen — die Bilder müssen sich gut überlappen.")
            case .walkAlongWalls: L("Nicht nur drehen: ein paar Schritte an der Wand entlang gehen.")
            }
        }
    }

    /// Darüber wird gewarnt (Grad pro Sekunde, gemittelt über `speedWindow`).
    public var maxTurnSpeed: Float = 30
    public var speedWindow: Double = 0.5
    /// Nach so viel Drehung muss die Kamera mindestens `minDisplacement` Meter versetzt sein.
    public var turnPerCheck: Float = 90
    public var minDisplacement: Float = 0.3

    private var recent: [(time: Double, pose: CameraPose)] = []
    private var checkStart: CameraPose?
    private var turnedSinceCheck: Float = 0
    private var last: CameraPose?
    /// Hinweis „gehen“ bleibt stehen, bis tatsächlich gegangen wurde.
    private var walkPendingFrom: CameraPose?

    public init() {}

    /// Jede ausgewertete Kamerapose (etwa 10 je Sekunde) hineingeben.
    public mutating func observe(_ pose: CameraPose, at time: Double) -> Advice? {
        recent.append((time, pose))
        recent.removeAll { time - $0.time > speedWindow * 2 }
        if let last { turnedSinceCheck += last.angle(to: pose) }
        last = pose
        if checkStart == nil { checkStart = pose }

        if let start = walkPendingFrom, simd_distance(start.position, pose.position) >= minDisplacement {
            walkPendingFrom = nil
        }
        if turnedSinceCheck >= turnPerCheck, let start = checkStart {
            if simd_distance(start.position, pose.position) < minDisplacement { walkPendingFrom = pose }
            checkStart = pose
            turnedSinceCheck = 0
        }

        if let speed = turnSpeed(now: time), speed > maxTurnSpeed { return .turnSlower }
        return walkPendingFrom == nil ? nil : .walkAlongWalls
    }

    /// Drehung pro Sekunde gegenüber der Pose vor etwa `speedWindow`.
    private func turnSpeed(now: Double) -> Float? {
        guard let reference = recent.first(where: { now - $0.time <= speedWindow }),
              let current = recent.last, now - reference.time >= speedWindow * 0.5 else { return nil }
        return reference.pose.angle(to: current.pose) / Float(now - reference.time)
    }
}
