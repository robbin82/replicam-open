// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Observation
import RealityKit
import SwiftUI // ObjectCaptureSession liegt im RealityKit-SwiftUI-Overlay
import ReplicamCore

/// Steuert Apples geführte Objektaufnahme. Apple wählt Kamera, Belichtung und Auslösezeitpunkt
/// selbst (inkl. LiDAR-Tiefe und Posen in den HEIC-Metadaten) — dort nachzuregeln würde die
/// Qualität verschlechtern, nicht verbessern.
@MainActor
@Observable
final class ObjectCaptureModel {
    let session = ObjectCaptureSession()
    let imagesFolder: URL
    private(set) var passes = 1
    private var observers: [Task<Void, Never>] = []

    /// Empfehlung: drei Umrundungen (oben, Mitte, unten bzw. nach dem Umdrehen).
    static let recommendedPasses = 3

    init(captureFolder: URL) {
        imagesFolder = captureFolder.appendingPathComponent(CaptureLayout.images, isDirectory: true)
    }

    static var isSupported: Bool { ObjectCaptureSession.isSupported }

    func start() {
        try? FileManager.default.createDirectory(at: imagesFolder, withIntermediateDirectories: true)
        var config = ObjectCaptureSession.Configuration()
        config.checkpointDirectory = imagesFolder.deletingLastPathComponent().appendingPathComponent(".checkpoint")
        // Mehr Bilder als Apples Standard — mehr Detail auf dem Mac.
        config.isOverCaptureEnabled = true
        session.start(imagesDirectory: imagesFolder, configuration: config)
        session.isAutoCaptureEnabled = true
    }

    /// Nächste Umrundung. `flipped`: Objekt wurde umgedreht (Unterseite erfassen).
    func nextPass(flipped: Bool) {
        if flipped { session.beginNewScanPassAfterFlip() } else { session.beginNewScanPass() }
        passes += 1
    }

    func finish() { session.finish() }
    func cancel() { session.cancel() }

    var shotCount: Int { session.numberOfShotsTaken }
    var maxShots: Int { session.maximumNumberOfInputImages }

    /// Rückmeldungen der Session in deutscher Sprache. Leere Menge = alles gut.
    var guidance: [String] {
        session.feedback.compactMap(Self.text(for:)).sorted()
    }

    static func text(for feedback: ObjectCaptureSession.Feedback) -> String? {
        switch feedback {
        case .objectTooClose: L("Etwas weiter weg.")
        case .objectTooFar: L("Näher ans Objekt.")
        case .movingTooFast: L("Langsamer bewegen.")
        case .environmentLowLight: L("Mehr Licht verbessert die Details.")
        case .environmentTooDark: L("Zu dunkel — Licht einschalten.")
        case .outOfFieldOfView: L("Objekt in die Bildmitte nehmen.")
        case .objectNotFlippable: L("Dieses Objekt besser nicht umdrehen — Unterseite von schräg unten aufnehmen.")
        case .overCapturing: L("Hier gibt es genug Bilder — weiter um das Objekt herum.")
        case .objectNotDetected: L("Objekt nicht erkannt — Rahmen anpassen.")
        @unknown default: nil
        }
    }
}
