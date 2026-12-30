// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Bildmodell, das die Station für „Teil finden“ benutzen kann.
public struct VisionModel: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    /// Wohin Fotos mit diesem Modell gehen; `nil` = sie bleiben auf dem Mac.
    public var destination: String?
    public var id: String { name }

    public init(name: String, destination: String? = nil) {
        self.name = name
        self.destination = destination
    }
}
