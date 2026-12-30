// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ImageIO
import UniformTypeIdentifiers
import ReplicamCore

/// Erkennt auf einem Foto Objekt oder Teilenummer. Austauschbar, damit Tests kein Modell brauchen.
public protocol PartIdentifier: Sendable {
    /// Wohin ein Foto ginge, wenn das Modell nicht auf diesem Mac läuft; `nil` = bleibt hier.
    func externalDestination() async throws -> String?
    func identify(jpeg: Data) async throws -> PartIdentification
}

/// Bildmodell in Ollama. Voreingestellt ist `127.0.0.1` — das Foto verlässt den Mac nicht. Modell und Adresse
/// stehen in der `config.json` der Station (`StationSettings`).
public struct OllamaPartIdentifier: PartIdentifier {
    let model: String
    let endpoint: URL

    public init(model: String, baseURL: URL) {
        self.model = model
        self.endpoint = baseURL.appendingPathComponent("api/chat")
    }

    /// Fremde Adresse in der `config.json` oder ein Cloud-Modell: Ollama reicht solche Anfragen an einen Anbieter
    /// weiter, auch wenn man es über `127.0.0.1` anspricht. Lässt sich das nicht klären, wird nichts gesendet.
    public func externalDestination() async throws -> String? {
        if let host = Self.foreignHost(endpoint) { return "\(model) · \(host)" }
        var request = URLRequest(url: endpoint.deletingLastPathComponent().appendingPathComponent("show"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model])
        let host = Self.cloudHost(model: model, show: try await Self.send(request, model: model))
        return host.map { "\(model) · \($0)" }
    }

    /// Rechnername, falls die Adresse nicht auf diesen Mac zeigt.
    static func foreignHost(_ url: URL) -> String? {
        let host = url.host(percentEncoded: false) ?? ""
        return ["127.0.0.1", "localhost", "::1"].contains(host.lowercased()) ? nil : (host.isEmpty ? "?" : host)
    }

    /// Anbieter laut Ollama (`remote_host` in `/api/show`), sonst am Namen erkannt (`…:cloud`, `…-cloud`).
    static func cloudHost(model: String, show: Data) -> String? {
        let info = (try? JSONSerialization.jsonObject(with: show)) as? [String: Any]
        return cloudHost(model: model, remoteHost: info?["remote_host"] as? String, remoteModel: info?["remote_model"] as? String)
    }

    static func cloudHost(model: String, remoteHost: String?, remoteModel: String?) -> String? {
        if let remoteHost, !remoteHost.isEmpty { return remoteHost }
        if let remoteModel, !remoteModel.isEmpty { return "Ollama Cloud" }
        let name = model.lowercased()
        return name.hasSuffix(":cloud") || name.hasSuffix("-cloud") ? "Ollama Cloud" : nil
    }

    static func send(_ request: URLRequest, model: String) async throws -> Data {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw IdentifyError.unreachable(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw IdentifyError.modelMissing(model) }
        guard status == 200 else { throw IdentifyError.status(status) }
        return data
    }

    static func prompt(language: String) -> String {
        """
        The photo shows an object, a component or a printed part number. Reply as JSON:
        object (short name in \(language)), brand (empty if unknown), part_numbers (only numbers visibly
        printed on it, otherwise an empty list — never invent any), search_terms (3 short English search
        terms that find a 3D-printable model of it on Printables or MakerWorld).
        """
    }

    static var schema: [String: Any] { [
        "type": "object",
        "properties": [
            "object": ["type": "string"], "brand": ["type": "string"],
            "part_numbers": ["type": "array", "items": ["type": "string"]],
            "search_terms": ["type": "array", "items": ["type": "string"]],
        ],
        "required": ["object", "brand", "part_numbers", "search_terms"],
    ] }

    /// Längste Kante fürs Bildmodell. Ein 4800-px-Foto ließ Ollama abstürzen
    /// (134 GB Grafikspeicher angefordert).
    public static let maxPixels = 1280

    /// Auf `maxPixels` verkleinern, egal was das iPhone schickt (Verteidigung in der Tiefe).
    static func downscaled(_ jpeg: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { throw IdentifyError.unreadablePhoto }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw IdentifyError.unreadablePhoto
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw IdentifyError.unreadablePhoto }
        return out as Data
    }

    public func identify(jpeg: Data) async throws -> PartIdentification {
        let jpeg = try Self.downscaled(jpeg)
        let body: [String: Any] = [
            "model": model, "stream": false, "think": false, "format": Self.schema,
            "messages": [["role": "user", "content": Self.prompt(language: L10n.language == "de" ? "German" : "English"), "images": [jpeg.base64EncodedString()]]],
        ]
        var request = URLRequest(url: endpoint, timeoutInterval: 300)  // Laden des Modells dauert beim ersten Mal
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await Self.send(request, model: model)
        guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = reply["message"] as? [String: Any], let content = message["content"] as? String else {
            throw PartIdentification.ParseError.notJSON
        }
        return try PartIdentification.parse(modelOutput: content)
    }

    public enum IdentifyError: Error, LocalizedError {
        case unreachable(String), status(Int), modelMissing(String), unreadablePhoto
        public var errorDescription: String? {
            switch self {
            case .unreachable(let why): L("Ollama auf dem Mac nicht erreichbar: \(why)")
            case .status(let code): L("Ollama antwortet mit Fehler \(code). Details im Ollama-Log auf dem Mac (~/.ollama/logs/server.log).")
            case .modelMissing(let name): L("Das Bildmodell fehlt auf dem Mac — dort `ollama pull \(name)` ausführen.")
            case .unreadablePhoto: L("Das Foto ließ sich auf dem Mac nicht lesen.")
            }
        }
    }
}
