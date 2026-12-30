// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ReplicamTransport

/// Was jeder an seiner Station anpassen kann, ohne Code zu ändern: `config.json` im Datenordner.
/// Fehlende Felder behalten ihre Voreinstellung.
public struct StationSettings: Codable, Equatable, Sendable {
    /// Bildmodell in Ollama für „Teil finden“. Leer = Fotoerkennung aus.
    public var visionModel = "qwen4:35b-a3b-nvfp4"
    /// Zeigt sie auf einen anderen Rechner, gehen die Fotos dorthin.
    public var ollamaURL = URL(string: "http://127.0.0.1:11434")!
    /// Druckprogramm, das STL-Dateien öffnet (Bundle-ID).
    public var slicerBundleID = "com.bambulab.bambu-studio"
    /// Nach einer Änderung einmal neu koppeln — der Port steht im QR-Code.
    public var port = stationDefaultPort

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StationSettings()
        visionModel = try c.decodeIfPresent(String.self, forKey: .visionModel) ?? d.visionModel
        ollamaURL = try c.decodeIfPresent(URL.self, forKey: .ollamaURL) ?? d.ollamaURL
        slicerBundleID = try c.decodeIfPresent(String.self, forKey: .slicerBundleID) ?? d.slicerBundleID
        port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? d.port
    }

    public static func load(from file: URL) throws -> StationSettings {
        guard FileManager.default.fileExists(atPath: file.path) else { return StationSettings() }
        return try JSONDecoder().decode(StationSettings.self, from: Data(contentsOf: file))
    }

    public func save(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: file, options: .atomic)
    }

    public var identifier: OllamaPartIdentifier? {
        visionModel.isEmpty ? nil : OllamaPartIdentifier(model: visionModel, baseURL: ollamaURL)
    }
}
