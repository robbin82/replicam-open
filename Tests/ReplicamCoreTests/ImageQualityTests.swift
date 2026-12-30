// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Testing
@testable import ReplicamCore

@Suite("Bildanalyse")
struct ImageQualityTests {
    @Test func flatImageHasNoSharpnessOrTexture() {
        let m = ImageQuality.analyze(TestImages.flat(128))
        #expect(abs(m.meanLuma - 128.0 / 255) < 1e-9)
        #expect(m.contrast == 0)
        #expect(m.sharpness == 0)
        #expect(m.textureCoverage == 0)
        #expect(m.clippedHighlights == 0)
        #expect(m.clippedShadows == 0)
    }

    @Test func checkerIsSharpAndTextured() {
        let m = ImageQuality.analyze(TestImages.checker())
        #expect(m.sharpness > CaptureAdvisor.Threshold.blurry * 10)
        #expect(m.textureCoverage > 0.15)
    }

    @Test func blurLowersSharpness() {
        let sharp = ImageQuality.analyze(TestImages.checker())
        let soft = ImageQuality.analyze(TestImages.blurred(TestImages.checker(), radius: 3))
        #expect(soft.sharpness < sharp.sharpness / 5)
    }

    @Test func clippingIsCounted() {
        let img = TestImages.withPatch(TestImages.flat(128), fraction: 0.25, value: 255)
        let m = ImageQuality.analyze(img)
        #expect(abs(m.clippedHighlights - 0.25) < 0.001)
        let dark = ImageQuality.analyze(TestImages.withPatch(TestImages.flat(128), fraction: 0.5, value: 0))
        #expect(abs(dark.clippedShadows - 0.5) < 0.001)
    }

    @Test func downsampleKeepsMeanAndRespectsMaxSide() {
        let img = TestImages.checker(cell: 32, size: 1024)
        let small = ImageQuality.downsample(img, maxSide: 256)
        #expect(small.width == 256 && small.height == 256)
        let a = ImageQuality.analyze(img).meanLuma, b = ImageQuality.analyze(small).meanLuma
        #expect(abs(a - b) < 0.01)
    }

    @Test func downsampleLeavesSmallImagesUntouched() {
        let img = TestImages.flat(10, size: 100)
        #expect(ImageQuality.downsample(img, maxSide: 512) == img)
    }

    @Test func tinyImageDoesNotCrash() {
        let m = ImageQuality.analyze(LumaImage(width: 2, height: 2, pixels: [0, 255, 255, 0]))
        #expect(m.sharpness == 0)
    }
}
