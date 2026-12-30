// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Testing
@testable import ReplicamCore

@Suite("Aufnahmehinweise")
struct CaptureAdvisorTests {
    @Test func goodImageGivesNoHints() {
        let a = CaptureAdvisor.assess(TestImages.checker(), kind: .object)
        #expect(a.isPerfect, "Hinweise nur, falls nötig — erhalten: \(a.hints.map(\.code))")
        #expect(a.canProceed)
        #expect(a.tuning == CaptureTuning())
    }

    @Test func darkImageBlocks() {
        let a = CaptureAdvisor.assess(TestImages.flat(10), kind: .room)
        #expect(!a.canProceed)
        #expect(a.hints.first?.code == .tooDark)
    }

    @Test func slightlyDarkRaisesExposure() {
        let a = CaptureAdvisor.assess(TestImages.checker(low: 20, high: 80), kind: .object)
        #expect(a.hints.contains { $0.code == .slightlyDark })
        #expect(a.tuning.exposureBias > 0)
        #expect(a.canProceed)
    }

    @Test func highlightsLowerExposureWithKindSpecificAdvice() {
        L10n.$override.withValue("de") {
        let img = TestImages.withPatch(TestImages.checker(), fraction: 0.1, value: 255)
        let obj = CaptureAdvisor.assess(img, kind: .object)
        let room = CaptureAdvisor.assess(img, kind: .room)
        #expect(obj.tuning.exposureBias < 0)
        let objAdvice = obj.hints.first { $0.code == .blownHighlights }?.advice ?? ""
        let roomAdvice = room.hints.first { $0.code == .blownHighlights }?.advice ?? ""
        #expect(objAdvice.contains("Mattierungs"))
        #expect(objAdvice.contains("Kreuzpolarisation"))
        #expect(roomAdvice.contains("Fenster"))
        }
    }

    @Test func blurryImageWarns() {
        let a = CaptureAdvisor.assess(TestImages.blurred(TestImages.checker(cell: 16), radius: 6), kind: .object)
        #expect(a.hints.contains { $0.code == .blurry })
    }

    @Test func lowTextureEnablesHighSensitivity() {
        let a = CaptureAdvisor.assess(TestImages.flat(128), kind: .object)
        #expect(a.tuning.highFeatureSensitivity)
        #expect(a.hints.contains { $0.code == .lowTexture })
    }

    @Test func hintsAreSortedBySeverity() {
        let a = CaptureAdvisor.assess(TestImages.flat(8), kind: .object)
        let severities = a.hints.map(\.severity)
        #expect(severities == severities.sorted(by: >))
    }

    @Test func tooBrightTakesMostNegativeBias() {
        let a = CaptureAdvisor.assess(TestImages.flat(250), kind: .object)
        #expect(a.tuning.exposureBias <= -0.7)
    }
}
