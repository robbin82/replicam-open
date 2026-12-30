// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ReplicamCore

/// Welche Bildmodelle es gibt und welches gilt. Austauschbar für Tests.
public protocol VisionModelCatalog: Sendable {
    func models() async throws -> [VisionModel]
    /// Leer = Fotoerkennung aus.
    func selected() throws -> String
    /// Merkt sich die Wahl dauerhaft; `nil` = Fotoerkennung aus.
    func select(_ name: String) throws -> (any PartIdentifier)?
}

/// Modelle aus Ollama, die Wahl steht in der `config.json`. Die Ollama-Adresse lässt sich bewusst nur
/// dort ändern, nicht vom iPhone aus.
public struct OllamaModelCatalog: VisionModelCatalog {
    let settingsFile: URL

    public init(settingsFile: URL) { self.settingsFile = settingsFile }

    public func models() async throws -> [VisionModel] {
        let base = try StationSettings.load(from: settingsFile).ollamaURL
        let request = URLRequest(url: base.appendingPathComponent("api/tags"), timeoutInterval: 15)
        return try Self.parse(try await OllamaPartIdentifier.send(request, model: ""),
                              foreignHost: OllamaPartIdentifier.foreignHost(base))
    }

    public func selected() throws -> String { try StationSettings.load(from: settingsFile).visionModel }

    public func select(_ name: String) throws -> (any PartIdentifier)? {
        var settings = try StationSettings.load(from: settingsFile)
        settings.visionModel = name
        try settings.save(to: settingsFile)
        return settings.identifier
    }

    /// Antwort von `/api/tags`; nur Modelle, die Bilder verstehen.
    static func parse(_ data: Data, foreignHost: String?) throws -> [VisionModel] {
        struct Tags: Decodable {
            struct Model: Decodable {
                var name: String
                var capabilities: [String]?
                var remote_host: String?
                var remote_model: String?
            }
            var models: [Model]
        }
        return try JSONDecoder().decode(Tags.self, from: data).models
            .filter { $0.capabilities?.contains("vision") == true }
            .map { VisionModel(name: $0.name, destination: foreignHost ?? OllamaPartIdentifier.cloudHost(
                model: $0.name, remoteHost: $0.remote_host, remoteModel: $0.remote_model)) }
            .sorted { $0.name < $1.name }
    }
}
