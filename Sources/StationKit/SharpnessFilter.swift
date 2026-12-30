// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ImageIO
import CoreGraphics
import ReplicamCore

/// Sortiert unscharfe Bilder vor der Rekonstruktion aus. Ein verwackeltes Bild bringt
/// keine Information, verschmiert aber die Textur — weniger ist hier mehr.
public enum SharpnessFilter {
    public struct Decision: Equatable, Sendable {
        public var keep: [Int]
        public var discard: [Int]
    }

    /// Verwirft Bilder, die *sowohl* deutlich unter dem Median der Serie liegen
    /// *als auch* absolut unscharf sind. Nie mehr als `maxDiscardFraction`,
    /// damit eine insgesamt weiche Serie nicht ausgedünnt wird, bis Lücken entstehen.
    public static func select(scores: [Double], relativeCutoff: Double = 0.35,
                              absoluteCutoff: Double = CaptureAdvisor.Threshold.blurry,
                              maxDiscardFraction: Double = 0.15) -> Decision {
        guard scores.count >= 10 else { return Decision(keep: Array(scores.indices), discard: []) }
        let sorted = scores.sorted()
        let median = sorted[sorted.count / 2]
        let candidates = scores.indices
            .filter { scores[$0] < median * relativeCutoff && scores[$0] < absoluteCutoff }
            .sorted { scores[$0] < scores[$1] }
        let limit = Int(Double(scores.count) * maxDiscardFraction)
        let discard = Set(candidates.prefix(limit))
        return Decision(keep: scores.indices.filter { !discard.contains($0) },
                        discard: discard.sorted())
    }

    /// Schärfe eines Bildes von der Platte (HEIC/JPEG/PNG), in Analysegröße.
    public static func sharpness(of url: URL) -> Double? {
        guard let luma = loadLuma(url, maxSide: CaptureAdvisor.analysisSide) else { return nil }
        return ImageQuality.analyze(luma).sharpness
    }

    /// Lädt ein verkleinertes Graustufenbild über ImageIO-Thumbnails (schnell, wenig Speicher).
    public static func loadLuma(_ url: URL, maxSide: Int) -> LumaImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return luma(from: cg)
    }

    public static func luma(from cg: CGImage) -> LumaImage? {
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? LumaImage(width: w, height: h, pixels: px) : nil
    }
}
