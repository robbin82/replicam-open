// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Fertige Druckmodelle zu einer Teilenummer finden: Text vom Foto → Suchbegriff → Archive.
///
/// Die Adressen baut immer diese Funktion, nie der Aufrufer — die Station öffnet so nur Suchen
/// auf bekannten Seiten, keine beliebigen Links, die über das Netz hereinkommen.
public enum PartSearch {
    public enum Site: String, Codable, Sendable, CaseIterable, Identifiable {
        case makerWorld, printables, thingiverse, web

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .makerWorld: "MakerWorld"
            case .printables: "Printables"
            case .thingiverse: "Thingiverse"
            case .web: L("Ganzes Web")
            }
        }

        /// MakerWorld zuerst: Dort lässt sich ein Modell direkt im Slicer öffnen.
        public func url(for query: String) -> URL? {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty, q.count <= PartSearch.maxQueryLength else { return nil }
            var c: URLComponents
            switch self {
            case .makerWorld:
                c = URLComponents(string: "https://makerworld.com/\(L10n.language)/search/models")!
                c.queryItems = [URLQueryItem(name: "keyword", value: q)]
            case .printables:
                c = URLComponents(string: "https://www.printables.com/search/models")!
                c.queryItems = [URLQueryItem(name: "q", value: q)]
            case .thingiverse:
                c = URLComponents(string: "https://www.thingiverse.com/search")!
                c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "type", value: "things")]
            case .web:
                // Ersatzteilhändler und Hersteller finden sich nur hier, oft mit Maßzeichnung.
                c = URLComponents(string: "https://duckduckgo.com/")!
                c.queryItems = [URLQueryItem(name: "q", value: "\(q) stl 3d print")]
            }
            return c.url
        }
    }

    public static let maxQueryLength = 80

    /// Wahrscheinliche Teilenummern zuerst: Buchstaben mit Ziffern vor reinen Zahlen. Zeilen mit
    /// Ziffern bleiben als Rückfall dabei, falls die Nummer Leerzeichen enthält („ABC 123 45“).
    public static func candidates(from lines: [String]) -> [String] {
        var tokens: [(text: String, score: Int)] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            for raw in trimmed.split(whereSeparator: { $0.isWhitespace }) {
                let token = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:()[]\"'"))
                let digits = token.filter(\.isNumber).count
                let letters = token.filter(\.isLetter).count
                guard token.count >= 4, digits > 0 else { continue }
                // Buchstaben + Ziffern (z. B. „A2V00001“) sind fast immer Teilenummern.
                tokens.append((token, (letters > 0 ? 2 : 1) * 100 + token.count))
            }
            if trimmed.count >= 4, trimmed.count <= maxQueryLength, trimmed.contains(where: \.isNumber) {
                tokens.append((trimmed, 50))
            }
        }
        var seen = Set<String>()
        return tokens.sorted { $0.score > $1.score }
            .map(\.text)
            .filter { seen.insert($0.lowercased()).inserted }
            .prefix(6)
            .map { $0 }
    }
}
