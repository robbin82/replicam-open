// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ReplicamCore
import os

private let log = Logger(subsystem: ProductInfo.identifier, category: "tailscale")

/// Name dieses Macs im Tailnet — damit das iPhone die Station auch außerhalb des WLANs findet.
public enum Tailscale {
    /// Der Link in /usr/local/bin bricht beim Aufruf ab („bundleIdentifier is unknown“);
    /// das Programm im App-Bundle funktioniert.
    static let binary = URL(fileURLWithPath: "/Applications/Tailscale.app/Contents/MacOS/Tailscale")

    /// MagicDNS-Name aus `tailscale status --json`, ohne abschließenden Punkt. `nil`, wenn
    /// Tailscale nicht läuft oder der Mac nicht angemeldet ist.
    public static func dnsName(fromStatusJSON data: Data) -> String? {
        struct Status: Decodable {
            struct Node: Decodable {
                let dnsName: String?
                enum CodingKeys: String, CodingKey { case dnsName = "DNSName" }
            }
            let backendState: String?
            let me: Node?
            enum CodingKeys: String, CodingKey { case backendState = "BackendState", me = "Self" }
        }
        let status: Status
        do { status = try JSONDecoder().decode(Status.self, from: data) } catch {
            log.warning("tailscale status unlesbar: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard status.backendState == "Running", let name = status.me?.dnsName, !name.isEmpty else { return nil }
        return name.hasSuffix(".") ? String(name.dropLast()) : name
    }

    /// Fragt die lokale Tailscale-App. Fehlt sie, gibt es eben keine Tailscale-Adresse.
    public static func currentDNSName() -> String? {
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { return nil }
        let p = Process()
        p.executableURL = binary
        p.arguments = ["status", "--json"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            log.warning("Tailscale nicht abfragbar: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            log.warning("tailscale status endete mit \(p.terminationStatus)")
            return nil
        }
        return dnsName(fromStatusJSON: data)
    }
}
