// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Was das lokale Bildmodell auf dem Mac auf einem Foto erkennt: Objekt oder Teilenummer.
public struct PartIdentification: Sendable, Codable, Equatable {
    /// Kurz, in der Sprache der Station, z. B. „Deckenrosette“.
    public var object: String
    public var brand: String
    /// Nur sichtbar aufgedruckte Nummern — das Modell soll keine erfinden.
    public var partNumbers: [String]
    /// Kurze englische Begriffe für die Druckarchive.
    public var searchTerms: [String]

    public init(object: String, brand: String = "", partNumbers: [String] = [], searchTerms: [String] = []) {
        self.object = object
        self.brand = brand
        self.partNumbers = partNumbers
        self.searchTerms = searchTerms
    }

    /// Suchbegriffe in sinnvoller Reihenfolge: Nummer schlägt Beschreibung, Marke davor.
    public var queries: [String] {
        var result = partNumbers.map { brand.isEmpty ? $0 : "\(brand) \($0)" }
        result += searchTerms.map { brand.isEmpty ? $0 : "\(brand) \($0)" }
        var seen = Set<String>()
        return result.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.count <= PartSearch.maxQueryLength && seen.insert($0.lowercased()).inserted }
    }

    /// Antwort des Modells lesen. Es hält das Schema nicht immer ein (gemessen:
    /// `"part_numbers": ""` statt `[]`), deshalb nachsichtig: Text oder Liste, fehlend = leer.
    public static func parse(modelOutput: String) throws -> PartIdentification {
        guard let data = modelOutput.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ParseError.notJSON
        }
        func text(_ key: String) -> String { (object[key] as? String)?.trimmingCharacters(in: .whitespaces) ?? "" }
        func list(_ key: String) -> [String] {
            let raw: [String] = (object[key] as? [Any])?.compactMap { $0 as? String } ?? [(object[key] as? String) ?? ""]
            return raw.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(6).map { $0 }
        }
        // Ohne Ziffer ist es keine Teilenummer — das Modell trug schon „Gehäuse“ ein.
        let numbers = list("part_numbers").filter { $0.contains(where: \.isNumber) }
        let result = PartIdentification(object: text("object"), brand: text("brand"),
                                        partNumbers: numbers, searchTerms: list("search_terms"))
        guard !result.object.isEmpty || !result.queries.isEmpty else { throw ParseError.empty }
        return result
    }

    public enum ParseError: Error, LocalizedError {
        case notJSON, empty
        public var errorDescription: String? {
            switch self {
            case .notJSON: L("Das Bildmodell hat unverständlich geantwortet.")
            case .empty: L("Das Bildmodell konnte auf dem Foto nichts erkennen.")
            }
        }
    }
}
