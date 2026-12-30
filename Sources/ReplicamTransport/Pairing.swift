// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ReplicamCore
import Security

/// Gemeinsamer Schlüssel zwischen iPhone und Mac. Der Mac erzeugt ihn und zeigt ihn
/// als QR-Code; das iPhone scannt ihn einmal und legt ihn in den Schlüsselbund.
/// Daraus wird der Pre-Shared-Key der TLS-Verbindung — ohne Schlüssel kein Handshake,
/// also weder Mitlesen noch fremde Aufträge.
public struct PairingSecret: Sendable, Equatable {
    public static let byteCount = 32
    public static let scheme = "replicam"

    public let key: Data
    /// Name der Station — dient beim Browsen zur Auswahl, ist aber kein Geheimnis.
    public let station: String
    /// Feste Adresse der Station außerhalb von Bonjour, z. B. ihr Tailscale-Name.
    /// Bonjour reicht nur im selben WLAN; über Tailscale gibt es kein Multicast.
    public let host: String?
    public let port: UInt16?

    public init(key: Data, station: String, host: String? = nil, port: UInt16? = nil) throws {
        guard key.count == Self.byteCount else { throw PairingError.wrongKeyLength(key.count) }
        guard !station.isEmpty else { throw PairingError.missingStation }
        self.key = key
        self.station = station
        self.host = host.flatMap { $0.isEmpty ? nil : $0 }
        self.port = port
    }

    /// Derselbe Schlüssel mit fester Adresse.
    public func with(host: String?, port: UInt16?) throws -> PairingSecret {
        try PairingSecret(key: key, station: station, host: host, port: port)
    }

    public static func generate(station: String) throws -> PairingSecret {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard status == errSecSuccess else { throw PairingError.randomFailed(status) }
        return try PairingSecret(key: Data(bytes), station: station)
    }

    /// Inhalt des QR-Codes, z. B. `replicam://pair?v=1&station=MacBook&key=…&host=mac.tailnet.ts.net&port=50800`.
    public var pairingURL: String {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = "pair"
        c.queryItems = [
            URLQueryItem(name: "v", value: String(scanProtocolVersionForPairing)),
            URLQueryItem(name: "station", value: station),
            URLQueryItem(name: "key", value: key.base64URLEncoded()),
        ]
        if let host, let port {
            c.queryItems! += [URLQueryItem(name: "host", value: host), URLQueryItem(name: "port", value: String(port))]
        }
        return c.string!
    }

    public static func parse(_ text: String) throws -> PairingSecret {
        guard let c = URLComponents(string: text), c.scheme == scheme, c.host == "pair" else {
            throw PairingError.notAPairingCode
        }
        let items = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard items["v"] == String(scanProtocolVersionForPairing) else { throw PairingError.unsupportedVersion }
        guard let station = items["station"], let encoded = items["key"],
              let key = Data(base64URLEncoded: encoded) else { throw PairingError.notAPairingCode }
        // Adresse ist optional (ältere Codes haben keine); halbe Angaben sind ein Fehler.
        let host = items["host"], portText = items["port"]
        guard (host == nil) == (portText == nil) else { throw PairingError.notAPairingCode }
        var port: UInt16?
        if let portText {
            guard let p = UInt16(portText), p > 0 else { throw PairingError.notAPairingCode }
            port = p
        }
        return try PairingSecret(key: key, station: station, host: host, port: port)
    }
}

/// Version des QR-Formats (unabhängig vom Nachrichtenprotokoll).
let scanProtocolVersionForPairing = 1

public enum PairingError: Error, Equatable, LocalizedError {
    case wrongKeyLength(Int)
    case missingStation
    case notAPairingCode
    case unsupportedVersion
    case randomFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .wrongKeyLength: L("Kopplungsschlüssel hat die falsche Länge")
        case .missingStation: L("Kopplungscode ohne Stationsnamen")
        case .notAPairingCode: L("Das ist kein Kopplungscode der Replicam-Station")
        case .unsupportedVersion: L("Kopplungscode stammt von einer anderen Version — Replicam-Station aktualisieren")
        case .randomFailed(let s): L("Zufallsgenerator fehlgeschlagen (\(s))")
        }
    }
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded s: String) {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        self.init(base64Encoded: b)
    }
}
