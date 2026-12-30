// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Observation
import ReplicamCore

/// Nutzereinstellungen. Standardwerte sind so gewählt, dass niemand etwas einstellen muss.
@MainActor
@Observable
final class AppSettings {
    private let defaults: UserDefaults

    var preset: QualityPreset { didSet { defaults.set(preset.rawValue, forKey: "preset") } }
    var exports: Set<ExportFormat> { didSet { defaults.set(exports.map(\.rawValue), forKey: "exports") } }
    /// Profi-Option: Rohbilder nicht löschen (z. B. um später mit anderer Software zu rechnen).
    var keepRawImages: Bool { didSet { defaults.set(keepRawImages, forKey: "keepRawImages") } }
    /// Vierecksnetz für die Weiterbearbeitung in Blender & Co.
    var quadMesh: Bool { didSet { defaults.set(quadMesh, forKey: "quadMesh") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preset = defaults.string(forKey: "preset").flatMap(QualityPreset.init(rawValue:)) ?? .maximum
        exports = Set((defaults.stringArray(forKey: "exports") ?? ["usdz", "obj", "stl"])
            .compactMap(ExportFormat.init(rawValue:)))
        keepRawImages = defaults.bool(forKey: "keepRawImages")
        quadMesh = defaults.bool(forKey: "quadMesh")
    }

    var plannerOptions: ReconstructionPlanner.Options {
        .init(preset: preset, exports: ExportFormat.allCases.filter(exports.contains), quadMesh: quadMesh)
    }
}
