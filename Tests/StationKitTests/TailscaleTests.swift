// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import StationKit

@Suite("Tailscale-Name")
struct TailscaleTests {
    @Test func takesOwnDNSNameWithoutTrailingDot() {
        let json = #"{"BackendState":"Running","Self":{"DNSName":"macbook-pro.tailnet.ts.net.","Online":true},"Peer":{}}"#
        #expect(Tailscale.dnsName(fromStatusJSON: Data(json.utf8)) == "macbook-pro.tailnet.ts.net")
    }

    @Test func noNameWhenNotRunning() {
        let json = #"{"BackendState":"Stopped","Self":{"DNSName":"macbook-pro.tailnet.ts.net."}}"#
        #expect(Tailscale.dnsName(fromStatusJSON: Data(json.utf8)) == nil)
    }

    @Test func noNameFromGarbageOrEmptyName() {
        #expect(Tailscale.dnsName(fromStatusJSON: Data("kein json".utf8)) == nil)
        #expect(Tailscale.dnsName(fromStatusJSON: Data(#"{"BackendState":"Running","Self":{"DNSName":""}}"#.utf8)) == nil)
    }
}
