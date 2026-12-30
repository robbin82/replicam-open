// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ReplicamCore

@Suite("Export für Bambu Studio")
struct SlicerExportTests {
    let id = UUID(uuidString: "1A2B3C4D-0000-0000-0000-000000000000")!

    @Test func keepsReadableNames() {
        #expect(SlicerExport.fileName(scanName: "Tüte (groß)", jobID: id) == "Tüte (groß) 1a2b3c4d.stl")
    }

    @Test func neutralizesPathsAndHiddenFiles() {
        let name = SlicerExport.fileName(scanName: "../../.ssh/authorized_keys", jobID: id)
        #expect(!name.contains("/"))
        #expect(!name.hasPrefix("."))
        #expect(name.hasSuffix(" 1a2b3c4d.stl"))
        #expect(SlicerExport.fileName(scanName: "...", jobID: id) == "Scan 1a2b3c4d.stl")
        #expect(SlicerExport.fileName(scanName: "", jobID: id) == "Scan 1a2b3c4d.stl")
    }

    @Test func limitsLength() {
        let name = SlicerExport.fileName(scanName: String(repeating: "x", count: 500), jobID: id)
        #expect(name.count == SlicerExport.maxNameLength + " 1a2b3c4d.stl".count)
    }
}
