// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ReplicamCore

@Suite("Bildauswahl Raum")
struct KeyframeSelectorTests {
    let sharp = 0.01
    func pose(_ x: Float, yaw: Float = 0) -> CameraPose {
        let rad = yaw * .pi / 180
        return CameraPose(position: [x, 0, 0], forward: [sin(rad), 0, -cos(rad)])
    }

    @Test func firstFrameIsKept() {
        var s = KeyframeSelector()
        #expect(s.offer(pose: pose(0), sharpness: sharp) == .keep)
    }

    @Test func standingStillIsRedundant() {
        var s = KeyframeSelector()
        _ = s.offer(pose: pose(0), sharpness: sharp)
        #expect(s.offer(pose: pose(0.05), sharpness: sharp) == .skipRedundant)
    }

    @Test func movingOrTurningKeeps() {
        var s = KeyframeSelector()
        _ = s.offer(pose: pose(0), sharpness: sharp)
        #expect(s.offer(pose: pose(0.3), sharpness: sharp) == .keep)
        #expect(s.offer(pose: pose(0.3, yaw: 20), sharpness: sharp) == .keep)
    }

    @Test func returningToEarlierSpotIsRedundant() {
        var s = KeyframeSelector()
        _ = s.offer(pose: pose(0), sharpness: sharp)
        _ = s.offer(pose: pose(1), sharpness: sharp)
        #expect(s.offer(pose: pose(0.02), sharpness: sharp) == .skipRedundant)
    }

    @Test func blurryFramesAreSkipped() {
        var s = KeyframeSelector()
        #expect(s.offer(pose: pose(0), sharpness: 0) == .skipBlurry)
        #expect(s.kept.isEmpty)
    }

    @Test func limitIsRespected() {
        var s = KeyframeSelector(policy: .init(minTranslation: 0.1, minRotationDegrees: 10, minSharpness: 0, maxFrames: 2))
        _ = s.offer(pose: pose(0), sharpness: sharp)
        _ = s.offer(pose: pose(1), sharpness: sharp)
        #expect(s.offer(pose: pose(2), sharpness: sharp) == .skipLimitReached)
    }

    @Test func angleIsSymmetricAndInDegrees() {
        #expect(abs(pose(0).angle(to: pose(0, yaw: 90)) - 90) < 0.01)
        #expect(abs(pose(0, yaw: 90).angle(to: pose(0)) - 90) < 0.01)
    }
}

@Suite("Rekonstruktionsplanung")
struct PlannerTests {
    @Test func usdzIsAlwaysExportedFirst() {
        let p = ReconstructionPlanner.plan(kind: .object, imageCount: 80, tuning: .init(),
                                           options: .init(exports: [.stl, .obj]))
        #expect(p.exports == [.usdz, .stl, .obj])
    }

    @Test func objectMaximumUsesCustomProfileWithPBR() {
        let p = ReconstructionPlanner.plan(kind: .object, imageCount: 80, tuning: .init(), options: .init())
        #expect(p.detail == .custom)
        #expect(p.textureSize == 8192)
        #expect(p.textureMaps == .all)
        #expect(p.objectMasking)
        #expect(!p.ignoreBoundingBox)
    }

    @Test func manyImagesUnlock16K() {
        let p = ReconstructionPlanner.plan(kind: .object, imageCount: 200, tuning: .init(), options: .init())
        #expect(p.textureSize == 16384)
    }

    @Test func roomsStayAt8KEvenWithManyImages() {
        // Regression: 16K ergab bei einem Raum 428 MB.
        let p = ReconstructionPlanner.plan(kind: .room, imageCount: 300, tuning: .init(), options: .init())
        #expect(p.textureSize == 8192)
    }

    @Test func roomsIgnoreBoundsAndMasking() {
        let p = ReconstructionPlanner.plan(kind: .room, imageCount: 300, tuning: .init(), options: .init())
        #expect(p.ignoreBoundingBox)
        #expect(!p.objectMasking)
        #expect(p.sequentialImages)
    }

    @Test func tuningIsCarriedOver() {
        var t = CaptureTuning(); t.highFeatureSensitivity = true
        let p = ReconstructionPlanner.plan(kind: .object, imageCount: 50, tuning: t, options: .init(preset: .high))
        #expect(p.highFeatureSensitivity)
        #expect(p.detail == .full)
    }

    @Test func previewIsCheap() {
        let p = ReconstructionPlanner.plan(kind: .room, imageCount: 50, tuning: .init(), options: .init(preset: .preview))
        #expect(p.detail == .preview)
        #expect(p.textureMaps == [.diffuse])
    }
}

@Suite("Aufräumen")
struct CleanupPolicyTests {
    let good = CleanupPolicy.ModelEvidence(fileExists: true, byteCount: 1000, checksumMatches: true, loadable: true)

    @Test func deletesOnlyWithFullEvidence() {
        #expect(CleanupPolicy.decide(evidence: good, keepRawImages: false) == .deleteImages)
    }

    @Test(arguments: [
        CleanupPolicy.ModelEvidence(fileExists: false, byteCount: 1000, checksumMatches: true, loadable: true),
        CleanupPolicy.ModelEvidence(fileExists: true, byteCount: 0, checksumMatches: true, loadable: true),
        CleanupPolicy.ModelEvidence(fileExists: true, byteCount: 1000, checksumMatches: false, loadable: true),
        CleanupPolicy.ModelEvidence(fileExists: true, byteCount: 1000, checksumMatches: true, loadable: false),
    ])
    func anyMissingEvidenceKeepsImages(_ e: CleanupPolicy.ModelEvidence) {
        guard case .keepImages = CleanupPolicy.decide(evidence: e, keepRawImages: false) else {
            Issue.record("Bilder dürfen ohne vollständigen Nachweis nicht gelöscht werden"); return
        }
    }

    @Test func keepSettingWins() {
        guard case .keepImages = CleanupPolicy.decide(evidence: good, keepRawImages: true) else {
            Issue.record("Einstellung ignoriert"); return
        }
    }

    @Test func stationKeepsDeliveredJobsForRefinementThenPurges() {
        let now = Date()
        #expect(!CleanupPolicy.stationShouldPurge(jobFinishedAt: now, deliveredAt: now, now: now))
        #expect(CleanupPolicy.stationShouldPurge(jobFinishedAt: now, deliveredAt: now.addingTimeInterval(-4 * 86400), now: now))
        #expect(CleanupPolicy.stationShouldPurge(jobFinishedAt: now, deliveredAt: now, released: true, now: now))
        #expect(!CleanupPolicy.stationShouldPurge(jobFinishedAt: now, deliveredAt: nil, now: now))
        #expect(CleanupPolicy.stationShouldPurge(jobFinishedAt: now.addingTimeInterval(-8 * 86400),
                                                 deliveredAt: nil, now: now))
        #expect(!CleanupPolicy.stationShouldPurge(jobFinishedAt: nil, deliveredAt: nil, now: now))
    }
}

@Suite("Protokoll-Verträglichkeit")
struct ProtocolCompatibilityTests {
    /// Ältere Apps schicken `fetchResult` ohne `offset` — muss weiter verstanden werden (als 0).
    @Test func fetchWithoutOffsetStillDecodes() throws {
        let id = UUID()
        let old = Data(#"{"fetchResult":{"jobID":"\#(id.uuidString)","name":"model.usdz"}}"#.utf8)
        #expect(try JSONDecoder().decode(ScanMessage.self, from: old) == .fetchResult(jobID: id, name: "model.usdz", offset: nil))
    }
}
