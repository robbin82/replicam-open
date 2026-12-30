// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Network
import Testing
import ReplicamCore
@testable import ReplicamTransport

@Suite("Kopplung")
struct PairingTests {
    @Test func roundTripThroughQRText() throws {
        let s = try PairingSecret.generate(station: "Test MacBook Pro")
        let parsed = try PairingSecret.parse(s.pairingURL)
        #expect(parsed == s)
    }

    @Test func addressSurvivesQRText() throws {
        let s = try PairingSecret.generate(station: "Mac").with(host: "mac.tailnet.ts.net", port: 50800)
        let parsed = try PairingSecret.parse(s.pairingURL)
        #expect(parsed.host == "mac.tailnet.ts.net")
        #expect(parsed.port == 50800)
        #expect(parsed == s)
    }

    @Test func codeWithoutAddressStillWorks() throws {
        let parsed = try PairingSecret.parse("replicam://pair?v=1&station=Mac&key=" + Data(count: 32).base64URLEncoded())
        #expect(parsed.host == nil && parsed.port == nil)
    }

    @Test func generatedKeysDiffer() throws {
        #expect(try PairingSecret.generate(station: "a").key != PairingSecret.generate(station: "a").key)
    }

    @Test(arguments: ["https://example.com", "replicam://other?x=1", "replicam://pair?v=1&station=x&key=AAAA",
                      "replicam://pair?v=9&station=x&key=" + Data(count: 32).base64URLEncoded(), "Hallo",
                      // Adresse nur halb oder mit ungültigem Port
                      "replicam://pair?v=1&station=x&host=mac&key=" + Data(count: 32).base64URLEncoded(),
                      "replicam://pair?v=1&station=x&host=mac&port=0&key=" + Data(count: 32).base64URLEncoded(),
                      "replicam://pair?v=1&station=x&host=mac&port=70000&key=" + Data(count: 32).base64URLEncoded()])
    func rejectsForeignCodes(_ text: String) {
        #expect(throws: PairingError.self) { try PairingSecret.parse(text) }
    }

    @Test func base64URLHasNoUnsafeCharacters() {
        let encoded = Data((0..<255).map { UInt8($0) }).base64URLEncoded()
        #expect(!encoded.contains("+") && !encoded.contains("/") && !encoded.contains("="))
        #expect(Data(base64URLEncoded: encoded) == Data((0..<255).map { UInt8($0) }))
    }
}

@Suite("Verbindungsparameter")
struct TransportParameterTests {
    /// Regression: Das Verbot von `.cellular` sperrte auch den Tailscale-Tunnel
    /// über 5G („POSIXErrorCode 50: Network is down").
    @Test func cellularIsAllowedSoTailscaleWorksOnTheGo() throws {
        let params = TransportParameters.make(secret: try PairingSecret.generate(station: "Test"))
        #expect(!(params.prohibitedInterfaceTypes ?? []).contains(.cellular))
        #expect(params.requiredInterfaceType != .wifi)
    }
}

/// Echte TLS-PSK-Verbindung über die Loopback-Schnittstelle.
@Suite("Verbindung", .serialized, .timeLimit(.minutes(1)))
struct ConnectionTests {
    func startEchoStation(_ secret: PairingSecret) async throws -> (StationListener, UInt16) {
        let listener = try StationListener(secret: secret, advertise: false)
        let port = try await listener.start { conn in
            Task {
                try await conn.start()
                for try await frame in conn.frames {
                    if case .hello = frame.message {
                        try await conn.send(.welcome(protocolVersion: scanProtocolVersion, station: secret.station))
                    } else {
                        try await conn.send(frame) // Echo
                    }
                }
            }
        }
        return (listener, port)
    }

    func client(_ secret: PairingSecret, port: UInt16) -> FramedConnection {
        FramedConnection(endpoint: .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!), secret: secret)
    }

    @Test func handshakeAndLargePayloadEcho() async throws {
        let secret = try PairingSecret.generate(station: "Test")
        let (listener, port) = try await startEchoStation(secret)
        defer { listener.stop() }

        let conn = client(secret, port: port)
        try await conn.start()
        defer { conn.close() }
        try await conn.send(.hello(protocolVersion: scanProtocolVersion, device: "Test"))
        let payload = Data((0..<FrameCodec.chunkBytes).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let job = UUID()
        try await conn.send(.fileChunk(jobID: job, name: "a.heic", offset: 0), payload: payload)

        var it = conn.frames.makeAsyncIterator()
        #expect(try await it.next()?.message == .welcome(protocolVersion: scanProtocolVersion, station: "Test"))
        let echo = try await it.next()
        #expect(echo?.message == .fileChunk(jobID: job, name: "a.heic", offset: 0))
        #expect(echo?.payload == payload)
    }

    @Test func wrongKeyCannotConnect() async throws {
        let secret = try PairingSecret.generate(station: "Test")
        let (listener, port) = try await startEchoStation(secret)
        defer { listener.stop() }

        let intruder = client(try PairingSecret.generate(station: "Test"), port: port)
        defer { intruder.close() }
        await #expect(throws: (any Error).self) {
            try await intruder.start()
            // Falls der Handshake verzögert scheitert: spätestens der Austausch muss scheitern.
            try await intruder.send(.hello(protocolVersion: 1, device: "x"))
            var it = intruder.frames.makeAsyncIterator()
            guard try await it.next() != nil else { throw TransportError.closed }
        }
    }
}
