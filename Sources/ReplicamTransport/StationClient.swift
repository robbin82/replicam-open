// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ReplicamCore

public enum ClientError: Error, LocalizedError, Equatable {
    case stationError(String)
    case jobFailed(String)
    case unexpected(String)
    case checksumMismatch(String)
    case disconnected

    public var errorDescription: String? {
        switch self {
        case .stationError(let s): L("Mac meldet: \(s)")
        case .jobFailed(let s): s
        case .unexpected(let s): L("Unerwartete Antwort vom Mac (\(s))")
        case .checksumMismatch(let n): L("Datei \(n) kam beschädigt an")
        case .disconnected: L("Verbindung zum Mac verloren")
        }
    }
}

public enum JobOutcome: Sendable, Equatable {
    case finished(QualityReport, [FileInfo])
    case failed(String)
}

/// iPhone-Seite des Protokolls. Läuft strikt nacheinander — eine Anfrage, dann die Antworten.
/// Wird auf dem Mac in Tests gegen die echte Station gefahren.
public actor StationClient {
    private let conn: FramedConnection
    private var iterator: AsyncThrowingStream<Frame, Error>.AsyncIterator
    public private(set) var stationName: String?

    public init(connection: FramedConnection) {
        self.conn = connection
        self.iterator = connection.frames.makeAsyncIterator()
    }

    public func connect(device: String) async throws -> String {
        try await conn.start()
        try await conn.send(.hello(protocolVersion: scanProtocolVersion, device: device))
        let frame = try await next()
        guard case .welcome(_, let station) = frame.message else {
            throw ClientError.unexpected("\(frame.message)")
        }
        stationName = station
        return station
    }

    /// Lädt eine Aufnahme hoch und startet die Berechnung. Ist der Auftrag auf dem Mac
    /// bereits in Arbeit oder fertig, wird nichts erneut übertragen.
    /// - Returns: `nil`, wenn die Berechnung läuft; sonst das schon bekannte Ergebnis.
    public func submit(jobID: UUID, plan: ReconstructionPlan, captureFolder: URL,
                       progress: @Sendable (Double) -> Void) async throws -> JobOutcome? {
        let files = try CaptureLayout.files(in: captureFolder)
        let imageCount = files.filter { $0.hasPrefix(CaptureLayout.images + "/") }.count
        try await conn.send(.createJob(jobID: jobID, plan: plan, imageCount: imageCount))
        switch try await next().message {
        case .progress(_, .receiving, _):
            break
        case .progress:
            return nil
        case .jobFinished(_, let report, let outputs):
            return .finished(report, outputs)
        case .jobFailed(_, let reason):
            throw ClientError.jobFailed(reason)
        case let other:
            throw ClientError.unexpected("\(other)")
        }

        let totalBytes = try files.reduce(Int64(0)) { $0 + (try Self.size(of: captureFolder.appendingPathComponent($1))) }
        var sent: Int64 = 0
        for name in files {
            let url = captureFolder.appendingPathComponent(name)
            let info = FileInfo(name: name, size: try Self.size(of: url), sha256: try Checksum.sha256(of: url))
            try await conn.send(.fileBegin(jobID: jobID, file: info))
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var offset: Int64 = 0
            while let chunk = try handle.read(upToCount: FrameCodec.chunkBytes), !chunk.isEmpty {
                try await conn.send(.fileChunk(jobID: jobID, name: name, offset: offset), payload: chunk)
                offset += Int64(chunk.count)
                sent += Int64(chunk.count)
                progress(totalBytes > 0 ? Double(sent) / Double(totalBytes) : 1)
            }
            try await conn.send(.fileEnd(jobID: jobID, name: name))
        }
        try await conn.send(.startJob(jobID: jobID))
        return nil
    }

    /// Wartet auf das Ergebnis und meldet unterwegs den Fortschritt.
    public func waitForResult(jobID: UUID, progress: @Sendable (JobStage, Double) -> Void) async throws -> JobOutcome {
        while true {
            let frame = try await next()
            switch frame.message {
            case .progress(let id, let stage, let fraction) where id == jobID:
                progress(stage, fraction)
            case .jobFinished(let id, let report, let files) where id == jobID:
                return .finished(report, files)
            case .jobFailed(let id, let reason) where id == jobID:
                return .failed(reason)
            case .progress, .jobFinished, .jobFailed:
                continue // anderer Auftrag
            case let other:
                throw ClientError.unexpected("\(other)")
            }
        }
    }

    /// Modell mit Nachbearbeitung neu rechnen lassen; Ergebnis danach mit `waitForResult` abholen.
    public func refine(jobID: UUID, adjustment: ModelAdjustment) async throws {
        try await conn.send(.refineJob(jobID: jobID, adjustment: adjustment))
    }

    /// Scan abschließen: Der Mac löscht seine Rohdaten sofort.
    public func release(jobID: UUID) async throws {
        try await conn.send(.releaseJob(jobID: jobID))
    }

    /// Lässt den Mac das Druck-STL im Slicer öffnen; liefert den Dateinamen dort.
    public func openInSlicer(jobID: UUID, name: String) async throws -> String {
        try await conn.send(.openInSlicer(jobID: jobID, name: name))
        while true {
            switch try await next().message {
            case .slicerOpened(let id, let file) where id == jobID: return file
            case .progress, .jobFinished, .jobFailed: continue  // laufende Aufträge melden sich dazwischen
            case let other: throw ClientError.unexpected("\(other)")
            }
        }
    }

    /// Öffnet die Teilesuche im Browser des Macs.
    public func openSearch(site: PartSearch.Site, query: String) async throws {
        try await conn.send(.openSearch(site: site, query: query))
        while true {
            switch try await next().message {
            case .searchOpened: return
            case .progress, .jobFinished, .jobFailed: continue
            case let other: throw ClientError.unexpected("\(other)")
            }
        }
    }

    /// Bildmodelle auf dem Mac und das gewählte (leer = aus).
    public func visionModels() async throws -> (models: [VisionModel], selected: String) {
        try await visionModels(after: .queryVisionModels)
    }

    public func selectVisionModel(_ name: String) async throws -> (models: [VisionModel], selected: String) {
        try await visionModels(after: .selectVisionModel(name: name))
    }

    private func visionModels(after request: ScanMessage) async throws -> (models: [VisionModel], selected: String) {
        try await conn.send(request)
        while true {
            switch try await next().message {
            case .visionModels(let models, let selected): return (models, selected)
            case .progress, .jobFinished, .jobFailed: continue
            case let other: throw ClientError.unexpected("\(other)")
            }
        }
    }

    public enum IdentifyReply: Sendable, Equatable {
        case identified(PartIdentification)
        /// Das Foto würde den Mac verlassen — erst fragen, dann mit `accepting:` erneut senden.
        case needsConsent(destination: String)
    }

    /// Foto vom Bildmodell auswerten lassen.
    public func identifyPart(jpeg: Data, accepting destination: String? = nil) async throws -> IdentifyReply {
        try await conn.send(.identifyPart(acceptedDestination: destination), payload: jpeg)
        while true {
            switch try await next().message {
            case .partIdentified(let result): return .identified(result)
            case .externalModel(let destination): return .needsConsent(destination: destination)
            case .progress, .jobFinished, .jobFailed: continue
            case let other: throw ClientError.unexpected("\(other)")
            }
        }
    }

    /// Fragt den Stand eines Auftrags ab (nach Neustart der App).
    public func query(jobID: UUID) async throws {
        try await conn.send(.queryJob(jobID: jobID))
    }

    /// Lädt die Ergebnisdateien und prüft jede Prüfsumme.
    ///
    /// Bricht die Verbindung ab (Bildschirm aus, WLAN weg), bleibt das Angefangene in `folder`
    /// liegen: Ein erneuter Aufruf mit demselben Ordner überspringt fertige Dateien und setzt
    /// angefangene fort. Die Teildatei trägt die Prüfsumme im Namen, damit ein Rest von einem
    /// älteren Modell (Nachbearbeitung) nie an das neue angehängt wird.
    public func download(jobID: UUID, files: [FileInfo], to folder: URL,
                         progress: @Sendable (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let total = max(files.reduce(Int64(0)) { $0 + $1.size }, 1)
        var received: Int64 = 0
        for info in files {
            let target = try PathSafety.resolve(info.name, under: folder)
            if FileManager.default.fileExists(atPath: target.path),
               (try? Checksum.sha256(of: target)) == info.sha256 {
                received += info.size
                progress(Double(received) / Double(total))
                continue
            }
            let partial = target.appendingPathExtension("\(info.sha256.prefix(16)).part")
            var checksum = StreamingChecksum()
            var have = try Self.resume(partial, into: &checksum)
            if have > info.size {
                try FileManager.default.removeItem(at: partial)
                checksum = StreamingChecksum()
                have = 0
            }
            if have == 0 { FileManager.default.createFile(atPath: partial.path, contents: nil) }
            received += have
            progress(Double(received) / Double(total))

            try await conn.send(.fetchResult(jobID: jobID, name: info.name, offset: have))
            guard case .fileBegin(_, let announced) = try await next().message, announced == info else {
                throw ClientError.unexpected("fileBegin für \(info.name) erwartet")
            }
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            try handle.seekToEnd()
            receiving: while true {
                let frame = try await next()
                switch frame.message {
                case .fileChunk(_, let name, let offset) where name == info.name:
                    if offset != have {
                        // Ältere Station ohne Wiederaufsetzen schickt ab 0: Teildatei verwerfen.
                        guard offset == 0 else { throw ClientError.unexpected("Block ab \(offset), erwartet \(have)") }
                        try handle.truncate(atOffset: 0)
                        received -= have
                        have = 0
                        checksum = StreamingChecksum()
                    }
                    try handle.write(contentsOf: frame.payload)
                    checksum.update(frame.payload)
                    have += Int64(frame.payload.count)
                    received += Int64(frame.payload.count)
                    progress(Double(received) / Double(total))
                case .fileEnd(_, let name) where name == info.name:
                    break receiving
                case .progress:
                    continue
                case let other:
                    throw ClientError.unexpected("\(other)")
                }
            }
            try handle.close()
            guard checksum.finalize() == info.sha256 else {
                try FileManager.default.removeItem(at: partial)
                throw ClientError.checksumMismatch(info.name)
            }
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.moveItem(at: partial, to: target)
        }
    }

    /// Liest eine angefangene Teildatei in die Prüfsumme ein und liefert ihre Länge (0, wenn es keine gibt).
    static func resume(_ partial: URL, into checksum: inout StreamingChecksum) throws -> Int64 {
        guard FileManager.default.fileExists(atPath: partial.path) else { return 0 }
        let handle = try FileHandle(forReadingFrom: partial)
        defer { try? handle.close() }
        var length: Int64 = 0
        while let block = try handle.read(upToCount: 4 << 20), !block.isEmpty {
            checksum.update(block)
            length += Int64(block.count)
        }
        return length
    }

    /// Bestätigt den Empfang — der Mac löscht daraufhin seine Kopie.
    public func acknowledge(jobID: UUID) async throws {
        try await conn.send(.ackDelivered(jobID: jobID))
    }

    public func close() { conn.close() }

    private func next() async throws -> Frame {
        // Lokale Kopie: ein Actor darf seinen Iterator nicht direkt über `await` mutieren.
        // Der Client ist strikt sequenziell, daher kein Wettlauf um den Iterator.
        var it = iterator
        let received = try await it.next(isolation: self)
        iterator = it
        guard let frame = received else { throw ClientError.disconnected }
        if case .error(let text) = frame.message { throw ClientError.stationError(text) }
        return frame
    }

    static func size(of url: URL) throws -> Int64 {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}
