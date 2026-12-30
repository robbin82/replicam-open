// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import CoreVideo
import ReplicamCore

/// Brücke von Kamerabildern zu `LumaImage`.
enum FrameAnalysis {
    /// Liest die Helligkeitsebene eines YCbCr-Kamerabildes (ARKit liefert 420f/420v)
    /// und verkleinert dabei durch Auslassen — schnell genug für jedes Kamerabild.
    static func luma(from buffer: CVPixelBuffer, maxSide: Int = CaptureAdvisor.analysisSide) -> LumaImage? {
        guard CVPixelBufferGetPlaneCount(buffer) >= 1 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let step = max(1, Int((Double(max(width, height)) / Double(maxSide)).rounded(.up)))
        let w = width / step, h = height / step
        guard w > 2, h > 2 else { return nil }
        let src = base.assumingMemoryBound(to: UInt8.self)
        var px = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = src.advanced(by: y * step * rowBytes)
            for x in 0..<w { px[y * w + x] = row[x * step] }
        }
        return LumaImage(width: w, height: h, pixels: px)
    }

    /// Kopiert eine LiDAR-Tiefenkarte (Float32, Meter) — aus ARKit wie aus AVFoundation.
    static func depthMap(_ buffer: CVPixelBuffer) -> DepthMap? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_DepthFloat32 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var meters = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float32.self)
            for x in 0..<w { meters[y * w + x] = row[x] }
        }
        return DepthMap(width: w, height: h, meters: meters)
    }
}
