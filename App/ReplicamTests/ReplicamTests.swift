// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import CoreVideo
import Foundation
import Testing
import simd
import ReplicamCore
@testable import Replicam

@Suite("Kamerabild-Analyse")
struct FrameAnalysisTests {
    /// Erzeugt ein YCbCr-Bild (wie ARKit) mit Schachbrett in der Helligkeitsebene.
    func yuvBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &buffer)
        let b = try #require(buffer)
        CVPixelBufferLockBaseAddress(b, [])
        let base = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        for y in 0..<height { for x in 0..<width { base[y * row + x] = ((x / 32 + y / 32) % 2 == 0) ? 60 : 190 } }
        CVPixelBufferUnlockBaseAddress(b, [])
        return b
    }

    @Test func downsamplesCameraFrame() throws {
        let luma = try #require(FrameAnalysis.luma(from: try yuvBuffer(width: 1920, height: 1440)))
        #expect(max(luma.width, luma.height) <= CaptureAdvisor.analysisSide)
        #expect(CaptureAdvisor.assess(luma, kind: .room).isPerfect)
    }
}

@Suite("Raum-Geometrie")
struct RoomGeometryTests {
    @Test func gravityPointsDownForUprightCamera() {
        // Kamera ohne Drehung: Kamera-Y zeigt nach oben → Schwerkraft (0, −1, 0).
        let g = RoomCaptureController.gravityInCamera(matrix_identity_float4x4)
        #expect(abs(g.y + 1) < 1e-6 && abs(g.x) < 1e-6 && abs(g.z) < 1e-6)
    }

    @Test func poseLooksAlongNegativeZ() {
        let p = RoomCaptureController.pose(from: matrix_identity_float4x4)
        #expect(p.forward == SIMD3<Float>(0, 0, -1))
    }

    @Test func depthBufferIsConverted() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 4, 3, kCVPixelFormatType_DepthFloat32, nil, &buffer)
        let b = try #require(buffer)
        CVPixelBufferLockBaseAddress(b, [])
        let row = CVPixelBufferGetBytesPerRow(b)
        for y in 0..<3 {
            let p = CVPixelBufferGetBaseAddress(b)!.advanced(by: y * row).assumingMemoryBound(to: Float32.self)
            for x in 0..<4 { p[x] = Float(y * 4 + x) }
        }
        CVPixelBufferUnlockBaseAddress(b, [])
        let map = try #require(FrameAnalysis.depthMap(b))
        #expect(map.meters == (0..<12).map(Float.init))
    }
}

@Suite("Bibliothek", .serialized)
@MainActor
struct LibraryTests {
    @Test func createUpdateDeleteCapture() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let lib = ScanLibrary(root: root)
        let scan = try lib.create(kind: .object)
        try Data([1]).write(to: lib.captureFolder(scan.id).appendingPathComponent("x"))
        lib.update(scan.id) { $0.name = "Vase" }
        #expect(ScanLibrary(root: root).scans.first?.name == "Vase")
        lib.deleteCapture(scan.id)
        #expect(!FileManager.default.fileExists(atPath: lib.captureFolder(scan.id).path))
        #expect(lib.scans.first?.imagesDeleted == true)
        lib.delete(scan.id)
        #expect(lib.scans.isEmpty)
    }

    @Test func settingsPersist() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let s = AppSettings(defaults: defaults)
        #expect(s.preset == .maximum)
        s.preset = .high
        s.exports = [.stl]
        #expect(AppSettings(defaults: defaults).preset == .high)
        #expect(AppSettings(defaults: defaults).plannerOptions.exports == [.stl])
    }
}
