// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ReplicamCore

@Suite("Aufnahmeformat")
struct CaptureLayoutTests {
    @Test func depthMapRoundTrip() throws {
        let d = DepthMap(width: 4, height: 3, meters: (0..<12).map { Float($0) * 0.37 })
        #expect(try DepthMap.decode(d.encoded()) == d)
        #expect(d.encoded().count == 8 + 12 * 4)
    }

    @Test func depthMapRejectsGarbage() {
        #expect(throws: DepthMap.DecodeError.badMagic) { try DepthMap.decode(Data("XXXX1234".utf8)) }
        var truncated = DepthMap(width: 2, height: 2, meters: [1, 2, 3, 4]).encoded()
        truncated.removeLast()
        #expect(throws: DepthMap.DecodeError.truncated) { try DepthMap.decode(truncated) }
    }

    @Test func pathsAreNumberedAndSafe() throws {
        #expect(CaptureLayout.imagePath(42) == "images/00042.heic")
        #expect(CaptureLayout.depthPath(42) == "depth/00042.depth")
        #expect(CaptureLayout.metaPath(42) == "meta/00042.json")
        for p in [CaptureLayout.imagePath(1), CaptureLayout.depthPath(1), CaptureLayout.metaPath(1)] {
            _ = try PathSafety.validate(p)
        }
    }

    @Test func listsFilesAndFrames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for sub in ["images", "depth", "meta"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        for i in [3, 1] {
            try Data([1]).write(to: root.appendingPathComponent(CaptureLayout.imagePath(i)))
            try Data([1]).write(to: root.appendingPathComponent(CaptureLayout.depthPath(i)))
        }
        try Data().write(to: root.appendingPathComponent("images/.DS_Store"))
        #expect(try CaptureLayout.frameIndices(in: root) == [1, 3])
        #expect(try CaptureLayout.files(in: root) == ["depth/00001.depth", "depth/00003.depth",
                                                      "images/00001.heic", "images/00003.heic"])
    }
}
