// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

public enum Checksum {
    /// SHA-256 einer Datei, gelesen in Blöcken — Modelle können hunderte MB groß sein.
    public static func sha256(of url: URL, blockSize: Int = 1 << 20) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let block = try handle.read(upToCount: blockSize), !block.isEmpty {
            hasher.update(data: block)
        }
        return hex(hasher.finalize())
    }

    public static func sha256(of data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Fortlaufende Prüfsumme beim Empfang in Stücken.
public struct StreamingChecksum: Sendable {
    private var hasher = SHA256()
    public init() {}
    public mutating func update(_ data: Data) { hasher.update(data: data) }
    public func finalize() -> String { Checksum.hex(hasher.finalize()) }
}
