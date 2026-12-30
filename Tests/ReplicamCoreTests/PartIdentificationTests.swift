// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ReplicamCore

@Suite("Bilderkennung")
struct PartIdentificationTests {
    /// Regression: echte Antwort mit Text statt Liste bei den Teilenummern.
    @Test func toleratesStringInsteadOfList() throws {
        let raw = #"{"object": "Deckenmedaillon", "brand": "", "part_numbers": "", "search_terms": ["ceiling medallion", "decorative rose", "ornate"]}"#
        let id = try PartIdentification.parse(modelOutput: raw)
        #expect(id.object == "Deckenmedaillon")
        #expect(id.partNumbers.isEmpty)
        #expect(id.queries == ["ceiling medallion", "decorative rose", "ornate"])
    }

    @Test func partNumbersComeFirstWithBrand() throws {
        let raw = #"{"object": "Korbrad", "brand": "Bosch", "part_numbers": ["00165314"], "search_terms": ["dishwasher wheel", "dishwasher wheel"]}"#
        let id = try PartIdentification.parse(modelOutput: raw)
        #expect(id.queries == ["Bosch 00165314", "Bosch dishwasher wheel"])
    }

    /// Regression: Das Modell trug ein Wort als Teilenummer ein.
    @Test func wordsAreNotPartNumbers() throws {
        let raw = #"{"object": "Winkel", "brand": "", "part_numbers": ["Gehäuse", "A-12"], "search_terms": ["bracket"]}"#
        #expect(try PartIdentification.parse(modelOutput: raw).partNumbers == ["A-12"])
    }

    @Test func rejectsGarbage() {
        #expect(throws: PartIdentification.ParseError.self) { try PartIdentification.parse(modelOutput: "Ich sehe eine Rosette.") }
        #expect(throws: PartIdentification.ParseError.self) { try PartIdentification.parse(modelOutput: "{}") }
    }
}
