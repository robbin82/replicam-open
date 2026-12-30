// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import CoreImage
import ReplicamCore
import ReplicamTransport

/// Ablageorte und Kopplungsschlüssel der Station.
public struct StationConfig: Sendable {
    public let base: URL

    public static let `default` = StationConfig(
        base: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(ProductInfo.identifier, isDirectory: true))

    public init(base: URL) { self.base = base }

    public var jobs: URL { base.appendingPathComponent("jobs", isDirectory: true) }
    public var settingsFile: URL { base.appendingPathComponent("config.json") }
    var secretFile: URL { base.appendingPathComponent("pairing.key") }

    /// Lädt den Schlüssel oder legt einen neuen an (Datei nur für den Nutzer lesbar).
    public func loadOrCreateSecret(station: String) throws -> PairingSecret {
        if let existing = try loadSecret(station: station) { return existing }
        return try rotateSecret(station: station)
    }

    public func loadSecret(station: String) throws -> PairingSecret? {
        guard FileManager.default.fileExists(atPath: secretFile.path) else { return nil }
        return try PairingSecret(key: Data(contentsOf: secretFile), station: station)
    }

    /// Neuer Schlüssel — alle bisher gekoppelten iPhones müssen neu scannen.
    public func rotateSecret(station: String) throws -> PairingSecret {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let secret = try PairingSecret.generate(station: station)
        try? FileManager.default.removeItem(at: secretFile)
        guard FileManager.default.createFile(atPath: secretFile.path, contents: secret.key,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return secret
    }

    public static var hostName: String {
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }
}

/// QR-Code im Terminal (zwei Modulzeilen je Textzeile über Halbblöcke).
public enum TerminalQR {
    public static func modules(for text: String) -> [[Bool]]? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage else { return nil }
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(image, from: image.extent),
              let luma = SharpnessFilter.luma(from: cg) else { return nil }
        return (0..<luma.height).map { y in (0..<luma.width).map { x in luma.pixels[y * luma.width + x] < 128 } }
    }

    public static func render(_ text: String) -> String? {
        guard var m = modules(for: text) else { return nil }
        // Ruhezone: zwei Module Rand (der Generator liefert bereits einen schmalen Rand).
        let w = m[0].count + 4
        m = [Array(repeating: false, count: w), Array(repeating: false, count: w)]
            + m.map { [false, false] + $0 + [false, false] }
            + [Array(repeating: false, count: w), Array(repeating: false, count: w)]
        if m.count % 2 == 1 { m.append(Array(repeating: false, count: w)) }
        var out = ""
        for y in stride(from: 0, to: m.count, by: 2) {
            for x in 0..<w {
                // Hell auf dunkel invertiert, damit es auf dunklen Terminals scannt.
                switch (m[y][x], m[y + 1][x]) {
                case (false, false): out += "█"
                case (false, true): out += "▀"
                case (true, false): out += "▄"
                case (true, true): out += " "
                }
            }
            out += "\n"
        }
        return out
    }
}
