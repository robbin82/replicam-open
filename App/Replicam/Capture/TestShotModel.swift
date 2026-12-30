// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import ARKit
import Observation
import ReplicamCore

/// Prüft vor der Aufnahme ein einzelnes Kamerabild: Licht, Schärfe, Struktur, Spiegelungen.
/// Dauert unter einer Sekunde; Hinweise erscheinen nur, wenn wirklich etwas zu tun ist.
@MainActor
@Observable
final class TestShotModel: NSObject, ARSessionDelegate {
    private(set) var assessment: CaptureAssessment?
    let session = ARSession()
    private let kind: ScanKind
    private var started = Date()
    private var analyzed = false

    init(kind: ScanKind) {
        self.kind = kind
        super.init()
        session.delegate = self
    }

    func start() {
        assessment = nil
        analyzed = false
        started = Date()
        let config = ARWorldTrackingConfiguration()
        session.run(config, options: [.resetTracking])
    }

    func stop() { session.pause() }

    func retry() { start() }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let buffer = frame.capturedImage
        MainActor.assumeIsolated {
            // Belichtungsautomatik erst einschwingen lassen.
            guard !analyzed, Date().timeIntervalSince(started) > 0.8 else { return }
            analyzed = true
            guard let luma = FrameAnalysis.luma(from: buffer) else { return }
            assessment = CaptureAdvisor.assess(luma, kind: kind)
            self.session.pause() // eigene Session, nicht der nonisolated Parameter
        }
    }
}
