// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ReplicamCore

@Suite("Sprachen")
struct L10nTests {
    @Test func textsFollowTheLanguage() {
        L10n.$override.withValue("de") { #expect(JobStage.finished.displayName == "Fertig") }
        L10n.$override.withValue("en") { #expect(JobStage.finished.displayName == "Done") }
    }

    @Test func placeholdersAreFilledInBothLanguages() {
        let count = 7
        L10n.$override.withValue("en") { #expect(L("Fertig (\(count))") == "Done (7)") }
        L10n.$override.withValue("de") { #expect(L("Fertig (\(count))") == "Fertig (7)") }
    }

    @Test func numbersAndDatesFollowTheLanguage() {
        L10n.$override.withValue("en") {
            #expect(MeasurementFormatting.length(0.114) == "11.4 cm")
            #expect(MeasurementFormatting.length(4.455) == "4.46 m" || MeasurementFormatting.length(4.455) == "4.45 m")
        }
        L10n.$override.withValue("de") { #expect(MeasurementFormatting.length(0.114) == "11,4 cm") }
    }

    @Test func missingTranslationFallsBackToTheCodeText() {
        L10n.$override.withValue("en") { #expect(L("Unübersetzter Prüftext") == "Unübersetzter Prüftext") }
    }

    @Test func searchLinksUseTheLanguage() throws {
        let url = L10n.$override.withValue("en") { PartSearch.Site.makerWorld.url(for: "bracket") }
        #expect(try #require(url).absoluteString.contains("/en/search"))
    }
}
