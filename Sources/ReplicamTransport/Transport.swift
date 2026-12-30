// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Network
import ReplicamCore
import os

/// Bonjour-Diensttyp der Replicam-Station.
public let stationServiceType = "_replicam._tcp"

private let log = Logger(subsystem: ProductInfo.identifier, category: "transport")

/// Fester Port der Station. Bonjour bräuchte ihn nicht, die Tailscale-Adresse im QR-Code schon.
public let stationDefaultPort: UInt16 = 50800

public enum TransportParameters {
    /// Feste Kennung des PSK — beide Seiten müssen dieselbe verwenden.
    static let pskIdentity = Data("replicam-station".utf8)

    /// TCP + TLS mit Pre-Shared-Key. Die PSK-Suiten sind TLS-1.2-Suiten, daher ist die
    /// Version fest auf 1.2 gesetzt; nur AEAD-Verfahren (ChaCha20-Poly1305, AES-GCM).
    public static func make(secret: PairingSecret) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        let key = secret.key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = pskIdentity.withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(sec, key as __DispatchData, identity as __DispatchData)
        for suite in [TLS_PSK_WITH_CHACHA20_POLY1305_SHA256, TLS_PSK_WITH_AES_256_GCM_SHA384] {
            sec_protocol_options_append_tls_ciphersuite(sec, tls_ciphersuite_t(rawValue: UInt16(suite))!)
        }
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv12)

        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        tcp.noDelay = true

        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = true
        // Mobilfunk NICHT verbieten: Unterwegs läuft der Tailscale-Tunnel (utun) über 5G, und
        // Network.framework rechnet die Schnittstelle unter dem Tunnel mit. Ein Verbot von
        // `.cellular` sperrt damit auch Tailscale — die App meldete „Network is down" (ENETDOWN).
        // Direkt über Mobilfunk ist die Station ohnehin nicht erreichbar (nur LAN oder Tailnet).
        return params
    }
}

public enum TransportError: Error, LocalizedError {
    case closed
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .closed: L("Verbindung wurde geschlossen")
        case .failed(let s): L("Verbindungsfehler: \(s)")
        }
    }
}

/// Eine Verbindung, die ganze `Frame`s sendet und empfängt.
public final class FramedConnection: @unchecked Sendable {
    // @unchecked: veränderlicher Zustand nur auf `queue`.
    public let connection: NWConnection
    private let queue: DispatchQueue
    private var decoder = FrameDecoder()
    private let continuation: AsyncThrowingStream<Frame, Error>.Continuation
    /// Eingehende Frames in Empfangsreihenfolge. Endet, wenn die Verbindung schließt.
    public let frames: AsyncThrowingStream<Frame, Error>
    private let readyContinuation: AsyncThrowingStream<Void, Error>.Continuation
    private let readyStream: AsyncThrowingStream<Void, Error>

    public init(_ connection: NWConnection, label: String = "conn") {
        self.connection = connection
        self.queue = DispatchQueue(label: "replicam.\(label)")
        (frames, continuation) = AsyncThrowingStream.makeStream()
        (readyStream, readyContinuation) = AsyncThrowingStream.makeStream()
    }

    public convenience init(endpoint: NWEndpoint, secret: PairingSecret) {
        self.init(NWConnection(to: endpoint, using: TransportParameters.make(secret: secret)), label: "client")
    }

    /// Startet die Verbindung und wartet, bis TLS steht.
    public func start() async throws {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.readyContinuation.yield()
                self.readyContinuation.finish()
            case .failed(let error):
                log.warning("Verbindung fehlgeschlagen: \(String(describing: error), privacy: .public)")
                self.readyContinuation.finish(throwing: TransportError.failed(String(describing: error)))
                self.continuation.finish(throwing: TransportError.failed(String(describing: error)))
            case .waiting(let error):
                // Bei falschem Schlüssel landet der Handshake hier statt in .failed.
                log.warning("Verbindung wartet: \(String(describing: error), privacy: .public)")
                self.readyContinuation.finish(throwing: TransportError.failed(String(describing: error)))
                self.connection.cancel()
            case .cancelled:
                self.readyContinuation.finish(throwing: TransportError.closed)
                self.continuation.finish()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveNext()
        for try await _ in readyStream { return }
        throw TransportError.closed
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do {
                    for frame in try self.decoder.feed(data) { self.continuation.yield(frame) }
                } catch {
                    log.error("Ungültiger Frame, Verbindung wird geschlossen: \(String(describing: error), privacy: .public)")
                    self.continuation.finish(throwing: error)
                    self.connection.cancel()
                    return
                }
            }
            if let error {
                self.continuation.finish(throwing: TransportError.failed(String(describing: error)))
                return
            }
            if isComplete {
                self.continuation.finish()
                return
            }
            self.receiveNext()
        }
    }

    public func send(_ frame: Frame) async throws {
        let data = try FrameCodec.encode(frame)
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { c.resume(throwing: TransportError.failed(String(describing: error))) }
                else { c.resume() }
            })
        }
    }

    public func send(_ message: ScanMessage, payload: Data = Data()) async throws {
        try await send(Frame(message, payload: payload))
    }

    public func close() {
        connection.cancel()
    }
}

/// Lauscht auf eingehende Verbindungen und kündigt die Station per Bonjour an.
public final class StationListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "replicam.listener")

    /// - Parameter port: `nil` = beliebiger freier Port (Bonjour teilt ihn mit).
    public init(secret: PairingSecret, port: UInt16? = nil, advertise: Bool = true) throws {
        let params = TransportParameters.make(secret: secret)
        listener = try port.map { try NWListener(using: params, on: NWEndpoint.Port(rawValue: $0)!) }
            ?? NWListener(using: params)
        if advertise {
            listener.service = NWListener.Service(name: secret.station, type: stationServiceType)
        }
    }

    /// Startet und liefert den tatsächlich verwendeten Port.
    public func start(onConnection: @escaping @Sendable (FramedConnection) -> Void) async throws -> UInt16 {
        listener.newConnectionHandler = { conn in
            onConnection(FramedConnection(conn, label: "station-peer"))
        }
        let (stream, cont) = AsyncThrowingStream<UInt16, Error>.makeStream()
        listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready:
                cont.yield(listener.port?.rawValue ?? 0)
                cont.finish()
            case .failed(let error):
                cont.finish(throwing: TransportError.failed(String(describing: error)))
            default:
                break
            }
        }
        listener.start(queue: queue)
        for try await port in stream { return port }
        throw TransportError.closed
    }

    public func stop() { listener.cancel() }
}

/// Sucht gekoppelte Stationen im lokalen Netz.
public final class StationBrowser: @unchecked Sendable {
    private let browser: NWBrowser
    private let queue = DispatchQueue(label: "replicam.browser")

    public init() {
        let params = NWParameters()
        params.includePeerToPeer = true
        browser = NWBrowser(for: .bonjour(type: stationServiceType, domain: nil), using: params)
    }

    /// Liefert laufend die aktuell sichtbaren Stationen (Name → Endpunkt).
    public func results() -> AsyncStream<[String: NWEndpoint]> {
        let (stream, cont) = AsyncStream<[String: NWEndpoint]>.makeStream()
        browser.browseResultsChangedHandler = { results, _ in
            var found: [String: NWEndpoint] = [:]
            for r in results {
                if case let .service(name, _, _, _) = r.endpoint { found[name] = r.endpoint }
            }
            cont.yield(found)
        }
        cont.onTermination = { [browser] _ in browser.cancel() }
        browser.start(queue: queue)
        return stream
    }
}
