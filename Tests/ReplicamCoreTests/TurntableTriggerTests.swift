// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ReplicamCore

@Suite("Drehteller-Auslöser")
struct TurntableTriggerTests {
    /// Einfarbiger Hintergrund mit gemustertem „Objekt“ in der Mitte. `turn` verschiebt das
    /// Muster wie eine Drehung, der Hintergrund bleibt stehen.
    func view(turn: Int, size: Int = 64) -> LumaImage {
        var px = [UInt8](repeating: 120, count: size * size)
        for y in 16..<48 {
            for x in 16..<48 {
                px[y * size + x] = ((x + turn) / 4 + y / 4) % 2 == 0 ? 40 : 220
            }
        }
        return LumaImage(width: size, height: size, pixels: px)
    }

    /// Hält ein Bild so lange, bis der Auslöser sich entscheidet (oder nach Grenze).
    func hold(_ t: inout TurntableTrigger, _ frame: LumaImage, frames: Int = 10) -> TurntableTrigger.Decision {
        var last = t.offer(frame)
        for _ in 1..<frames {
            if case .capture = last { return last }
            last = t.offer(frame)
        }
        return last
    }

    @Test func firstStillFrameIsCaptured() {
        var t = TurntableTrigger()
        #expect(hold(&t, view(turn: 0)) == .capture(largeStep: false))
    }

    @Test func waitsUntilImageIsStill() {
        var t = TurntableTrigger()
        #expect(t.offer(view(turn: 0)) == .moving)        // kein Vorgänger
        for _ in 1..<t.policy.stillFrames {
            #expect(t.offer(view(turn: 0)) == .settling)
        }
        #expect(t.offer(view(turn: 0)) == .capture(largeStep: false))
    }

    @Test func turningResetsStillness() {
        var t = TurntableTrigger()
        _ = t.offer(view(turn: 0))
        _ = t.offer(view(turn: 0))
        #expect(t.offer(view(turn: 2)) == .moving)
        #expect(t.offer(view(turn: 2)) == .settling)
    }

    @Test func sameViewIsNotCapturedTwice() {
        var t = TurntableTrigger()
        _ = hold(&t, view(turn: 0))
        #expect(hold(&t, view(turn: 0)) == .unchanged)
    }

    @Test func smallTurnIsCapturedAfterSettling() {
        var t = TurntableTrigger()
        _ = hold(&t, view(turn: 0))
        _ = t.offer(view(turn: 1))
        #expect(hold(&t, view(turn: 2)) == .capture(largeStep: false))
    }

    @Test func largeTurnIsFlaggedRelativeToUsualSteps() {
        var t = TurntableTrigger()
        _ = hold(&t, view(turn: 0))
        for turn in 1...3 {   // drei gleichmäßige kleine Schritte
            #expect(hold(&t, view(turn: turn)) == .capture(largeStep: false))
        }
        // Halbe Musterperiode: jedes Objektpixel kippt — viermal so viel wie üblich.
        #expect(hold(&t, view(turn: 7)) == .capture(largeStep: true))
    }

    @Test func noLargeStepVerdictBeforeEnoughSteps() {
        var t = TurntableTrigger()
        _ = hold(&t, view(turn: 0))
        #expect(hold(&t, view(turn: 4)) == .capture(largeStep: false))
    }

    @Test func medianOfEvenAndOddCounts() {
        #expect(TurntableTrigger.median([3, 1, 2]) == 2)
        #expect(TurntableTrigger.median([4, 1, 2, 3]) == 2.5)
    }

    @Test func newRingCapturesImmediately() {
        var t = TurntableTrigger()
        _ = hold(&t, view(turn: 0))
        t.startRing()
        #expect(hold(&t, view(turn: 0)) == .capture(largeStep: false))
    }

    @Test func pausedNeverCaptures() {
        var t = TurntableTrigger()
        t.pause()
        #expect(t.isPaused)
        // Ruhiges, neues Bild — ohne Pause würde sofort ausgelöst.
        #expect(hold(&t, view(turn: 0), frames: 20) == .paused)
    }

    @Test func resumeWaitsForFreshStillness() {
        var t = TurntableTrigger()
        t.pause()
        _ = hold(&t, view(turn: 0), frames: 20)
        t.resume()
        #expect(!t.isPaused)
        // Ruhe aus der Pause zählt nicht: erst wieder mehrere ruhige Folgebilder sammeln.
        #expect(t.offer(view(turn: 0)) == .moving)
        #expect(t.offer(view(turn: 0)) == .settling)
        #expect(hold(&t, view(turn: 0)) == .capture(largeStep: false))
    }

    @Test func resumeWithinRingKeepsLastShot() {
        var t = TurntableTrigger()
        _ = hold(&t, view(turn: 0))
        t.pause()
        _ = hold(&t, view(turn: 0), frames: 20)
        t.resume()
        // Dieselbe Ansicht wie vor der Pause wird nicht doppelt aufgenommen.
        #expect(hold(&t, view(turn: 0)) == .unchanged)
    }

    @Test func pauseAfterNewRingCapturesFirstStillFrameOnResume() {
        var t = TurntableTrigger()
        _ = hold(&t, view(turn: 0))
        t.startRing()
        t.pause()
        _ = hold(&t, view(turn: 4), frames: 20)
        t.resume()
        #expect(hold(&t, view(turn: 0)) == .capture(largeStep: false))
    }

    @Test func sensorNoiseCountsAsStill() {
        var t = TurntableTrigger()
        let base = view(turn: 0)
        // ±6 Helligkeitsstufen Rauschen liegen unter der Pixelschwelle.
        let noisy = LumaImage(width: base.width, height: base.height,
                              pixels: base.pixels.enumerated().map { i, p in UInt8(Int(p) + (i % 2 == 0 ? 6 : -6)) })
        _ = t.offer(base)
        #expect(t.offer(noisy) == .settling)
    }

    @Test func changedFractionCountsOnlyDifferencesAboveDelta() {
        let a = LumaImage(width: 2, height: 2, pixels: [0, 0, 0, 0])
        let b = LumaImage(width: 2, height: 2, pixels: [0, 15, 16, 200])
        #expect(TurntableTrigger.changedFraction(a, b, delta: 16) == 0.5)
    }
}

@Suite("Scanarten")
struct ScanKindTests {
    @Test func turntableIsAnObjectWithFrameFiles() {
        #expect(ScanKind.turntable.isObject)
        #expect(ScanKind.turntable.hasFrameFiles)
        #expect(ScanKind.object.isObject && !ScanKind.object.hasFrameFiles)
        #expect(!ScanKind.room.isObject && ScanKind.room.hasFrameFiles)
    }

    @Test func turntablePlanMasksObjectAndKeepsBoundingBox() {
        let plan = ReconstructionPlanner.plan(kind: .turntable, imageCount: 108, tuning: CaptureTuning(),
                                              options: .init(preset: .maximum, exports: [.usdz]))
        #expect(plan.objectMasking)
        #expect(plan.sequentialImages)
        #expect(!plan.ignoreBoundingBox)
        #expect(plan.detail == .custom)
        #expect(plan.textureSize == 8192)
    }

    @Test func defaultNameUsesDisplayName() {
        L10n.$override.withValue("de") {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let date = cal.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 16, minute: 2))!
        #expect(ScanRecord.defaultName(kind: .turntable, date: date, calendar: cal) == "Drehteller 31.10.2026 16:02")
        }
    }
}
