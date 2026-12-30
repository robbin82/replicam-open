// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ReplicamCore

@Suite("Teilesuche")
struct PartSearchTests {
    @Test func partNumbersComeFirst() {
        let found = PartSearch.candidates(from: ["IKEA", "Art.-Nr. 10075389", "MADE IN SWEDEN", "A2V00001"])
        #expect(found.first == "A2V00001")
        #expect(found.contains("10075389"))
        #expect(!found.contains("IKEA"))  // reine Wörter sind keine Nummer
    }

    @Test func wholeLinesStayAsFallback() {
        let found = PartSearch.candidates(from: ["ABC 123 45"])
        #expect(found.contains("ABC 123 45"))
    }

    @Test func duplicatesAndNoiseAreDropped() {
        let found = PartSearch.candidates(from: ["x1", "  ", "AB12CD", "ab12cd"])
        #expect(found == ["AB12CD"])
    }

    @Test func urlsAreEncodedAndBounded() throws {
        let url = try #require(PartSearch.Site.makerWorld.url(for: " A2V 0001&x=1 "))
        #expect(url.host == "makerworld.com")
        let item = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first
        #expect(item?.name == "keyword" && item?.value == "A2V 0001&x=1")
        #expect(PartSearch.Site.web.url(for: "") == nil)
        #expect(PartSearch.Site.web.url(for: String(repeating: "x", count: 81)) == nil)
        for site in PartSearch.Site.allCases { #expect(site.url(for: "123")?.scheme == "https") }
    }
}
