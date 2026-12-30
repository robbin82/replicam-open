// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Testing
@testable import ReplicamCore

@Test func copyrightNenntErstelljahrUndNexusVoid() {
    #expect(ProductInfo.copyright.hasPrefix("© 2026 "))
    #expect(ProductInfo.copyright.contains("nexus-void"))
}
