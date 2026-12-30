// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ReplicamCore
import ReplicamTransport

/// Herz der Replicam-Station: nimmt Aufträge an, rechnet sie nacheinander und liefert aus.
/// Es läuft immer nur eine Rekonstruktion gleichzeitig — die Photogrammetrie nutzt
/// den Mac ohnehin voll aus, zwei parallel wären beide langsamer.
public actor StationServer {
    public let stationName: String
    let store: JobStore
    let reconstructor: any Reconstructor
    private var subscribers: [UUID: [ObjectIdentifier: FramedConnection]] = [:]
    private var receivers: [ObjectIdentifier: [UUID: UploadReceiver]] = [:]
    private var queue: [UUID] = []
    private var running: UUID?
    private var lastProgressSent: [UUID: Date] = [:]
    /// Hier landen STL-Dateien für den Slicer — sichtbar in Dokumente, anders als der Auftragsspeicher.
    let slicerFolder: URL?
    /// Öffnet eine Datei im Slicer; austauschbar, damit Tests kein Programm starten.
    let openInSlicer: @Sendable (URL) throws -> Void
    /// Öffnet eine Webadresse im Standardbrowser des Macs.
    let openURL: @Sendable (URL) throws -> Void
    private var identifier: (any PartIdentifier)?
    let catalog: (any VisionModelCatalog)?

    public init(stationName: String, store: JobStore, reconstructor: any Reconstructor,
                slicerFolder: URL? = nil, openInSlicer: @escaping @Sendable (URL) throws -> Void = { _ in },
                openURL: @escaping @Sendable (URL) throws -> Void = { _ in },
                identifier: (any PartIdentifier)? = nil, catalog: (any VisionModelCatalog)? = nil) {
        self.openURL = openURL
        self.identifier = identifier
        self.catalog = catalog
        self.stationName = stationName
        self.store = store
        self.reconstructor = reconstructor
        self.slicerFolder = slicerFolder
        self.openInSlicer = openInSlicer
    }

    /// Nach einem Neustart: abgebrochene Aufträge wieder einreihen (der Checkpoint
    /// der Photogrammetrie lässt sie dort weitermachen) und Altlasten löschen.
    public func recover() {
        let purged = store.purge()
        if !purged.isEmpty { stationLog.info("\(purged.count) alte Aufträge entfernt") }
        for var job in store.all() where [.queued, .filtering, .reconstructing, .exporting].contains(job.stage) {
            job.stage = .queued
            try? store.save(job)
            queue.append(job.id)
        }
        pump()
    }

    // MARK: - Verbindungen

    public func serve(_ conn: FramedConnection) async {
        let key = ObjectIdentifier(conn)
        do {
            try await conn.start()
            for try await frame in conn.frames {
                do {
                    try await handle(frame, from: conn)
                } catch {
                    stationLog.warning("Nachricht abgelehnt: \(error.localizedDescription, privacy: .public)")
                    try? await conn.send(.error(error.localizedDescription))
                }
            }
        } catch {
            stationLog.info("Verbindung beendet: \(error.localizedDescription, privacy: .public)")
        }
        receivers[key]?.values.forEach { $0.abortAll() }
        receivers[key] = nil
        for job in subscribers.keys { subscribers[job]?[key] = nil }
    }

    func handle(_ frame: Frame, from conn: FramedConnection) async throws {
        let key = ObjectIdentifier(conn)
        switch frame.message {
        case .hello(let version, let device):
            guard version == scanProtocolVersion else {
                try await conn.send(.error(L("App und Replicam-Station passen nicht zusammen (Protokoll \(version) ≠ \(scanProtocolVersion)). Bitte beide aktualisieren.")))
                conn.close()
                return
            }
            stationLog.info("Verbunden: \(device, privacy: .public)")
            try await conn.send(.welcome(protocolVersion: scanProtocolVersion, station: stationName))

        case .createJob(let id, let plan, let count):
            subscribe(conn, to: id)
            if store.exists(id), let existing = try? store.load(id), existing.stage != .failed {
                try await sendState(existing, to: conn)
                return
            }
            if store.exists(id) { try store.delete(id) }
            let job = JobState(id: id, plan: plan, expectedImages: count)
            try store.create(job)
            try await conn.send(.progress(jobID: id, stage: .receiving, fraction: 0))

        case .fileBegin(let id, let info):
            try receiver(for: id, key: key).begin(info)

        case .fileChunk(let id, let name, let offset):
            try receiver(for: id, key: key).chunk(name: name, offset: offset, data: frame.payload)

        case .fileEnd(let id, let name):
            try receiver(for: id, key: key).end(name: name)
            var job = try store.load(id)
            if !job.receivedFiles.contains(name) { job.receivedFiles.append(name) }
            job.fraction = Double(job.receivedFiles.filter { $0.hasPrefix(CaptureLayout.images + "/") }.count)
                / Double(max(job.expectedImages, 1))
            try store.save(job)
            if shouldSendProgress(id) {
                try await conn.send(.progress(jobID: id, stage: .receiving, fraction: min(job.fraction, 1)))
            }

        case .startJob(let id):
            subscribe(conn, to: id)
            var job = try store.load(id)
            guard job.stage == .receiving || job.stage == .failed else {
                try await sendState(job, to: conn)
                return
            }
            job.stage = .queued
            job.fraction = 0
            job.failureReason = nil
            try store.save(job)
            receivers[key]?[id] = nil
            queue.append(id)
            await broadcast(.progress(jobID: id, stage: .queued, fraction: 0), job: id)
            pump()

        case .queryJob(let id):
            subscribe(conn, to: id)
            guard store.exists(id) else {
                try await conn.send(.jobFailed(jobID: id, reason: L("Auftrag auf dem Mac unbekannt — bitte erneut senden")))
                return
            }
            try await sendState(try store.load(id), to: conn)

        case .fetchResult(let id, let name, let offset):
            let job = try store.load(id)
            guard let info = job.outputs.first(where: { $0.name == name }) else {
                throw UploadError.unknownFile(name)
            }
            // Ungültiger Wiederaufsetzpunkt: von vorn. Der Client erkennt das am ersten Block.
            let start = offset.flatMap { (0...info.size).contains($0) ? $0 : nil } ?? 0
            try await sendFile(store.output(id).appendingPathComponent(info.name), info: info, job: id,
                               from: start, over: conn)

        case .ackDelivered(let id):
            var job = try store.load(id)
            job.delivered = true
            job.deliveredAt = Date()
            try store.save(job)
            subscribers[id] = nil
            stationLog.info("Auftrag \(id, privacy: .public) ausgeliefert, Rohdaten bleiben für die Nachbearbeitung")

        case .refineJob(let id, let adjustment):
            subscribe(conn, to: id)
            guard store.exists(id), var job = try? store.load(id),
                  FileManager.default.fileExists(atPath: store.input(id).path) else {
                try await conn.send(.jobFailed(jobID: id, reason: L("Die Bilder sind auf dem Mac schon gelöscht — Nachbearbeitung geht nur innerhalb von 3 Tagen.")))
                return
            }
            guard job.stage == .finished || job.stage == .failed else {
                try await sendState(job, to: conn)
                return
            }
            job.adjustment = adjustment
            job.stage = .queued
            job.fraction = 0
            job.failureReason = nil
            job.delivered = false
            try store.save(job)
            queue.append(id)
            await broadcast(.progress(jobID: id, stage: .queued, fraction: 0), job: id)
            pump()

        case .releaseJob(let id):
            if store.exists(id) { try store.delete(id) }
            subscribers[id] = nil
            stationLog.info("Auftrag \(id, privacy: .public) abgeschlossen und gelöscht")

        case .openInSlicer(let id, let name):
            guard let slicerFolder else { throw StationError.noSlicer }
            // Nur die eigene Datei des Auftrags — das iPhone liefert keinen Pfad.
            let source = store.output(id).appendingPathComponent("model.stl")
            guard store.exists(id), FileManager.default.fileExists(atPath: source.path) else {
                throw StationError.modelGone
            }
            try FileManager.default.createDirectory(at: slicerFolder, withIntermediateDirectories: true)
            let target = slicerFolder.appendingPathComponent(SlicerExport.fileName(scanName: name, jobID: id))
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.copyItem(at: source, to: target)
            try openInSlicer(target)
            stationLog.info("Im Slicer geöffnet: \(target.lastPathComponent, privacy: .public)")
            try await conn.send(.slicerOpened(jobID: id, file: target.lastPathComponent))

        case .openSearch(let site, let query):
            guard let url = site.url(for: query) else { throw StationError.invalidSearch }
            try openURL(url)
            try await conn.send(.searchOpened)

        case .queryVisionModels:
            guard let catalog else { throw StationError.noIdentifier }
            try await conn.send(.visionModels(models: try await catalog.models(), selected: try catalog.selected()))

        case .selectVisionModel(let name):
            guard let catalog else { throw StationError.noIdentifier }
            let models = try await catalog.models()
            // Nur, was Ollama selbst anbietet — kein beliebiger Text vom Gerät in die Einstellungen.
            guard name.isEmpty || models.contains(where: { $0.name == name }) else { throw StationError.unknownModel(name) }
            identifier = try catalog.select(name)
            try await conn.send(.visionModels(models: models, selected: name))

        case .identifyPart(let acceptedDestination):
            guard let identifier else { throw StationError.noIdentifier }
            // Nur JPEG annehmen (SOI-Marke): Das Bild geht an das Modell, nicht in eine Datei.
            guard frame.payload.count > 3, frame.payload.prefix(3) == Data([0xFF, 0xD8, 0xFF]) else {
                throw StationError.notAPhoto
            }
            if let destination = try await identifier.externalDestination(), destination != acceptedDestination {
                try await conn.send(.externalModel(destination: destination))
                return
            }
            let result = try await identifier.identify(jpeg: frame.payload)
            try await conn.send(.partIdentified(result))

        case .welcome, .progress, .jobFinished, .jobFailed, .slicerOpened, .searchOpened, .partIdentified, .externalModel, .visionModels, .error:
            throw StationError.unexpectedMessage
        }
    }

    // MARK: - Abarbeitung

    private func pump() {
        guard running == nil, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        running = id
        Task { await self.run(id) }
    }

    private func run(_ id: UUID) async {
        defer { running = nil; pump() }
        guard var job = try? store.load(id) else { return }
        let started = Date()
        let progress: ProgressHandler = { [weak self] stage, fraction in
            Task { await self?.reportProgress(id, stage: stage, fraction: fraction) }
        }
        do {
            let geometry = try Self.geometry(for: job)
            let result = try await reconstructor.reconstruct(input: store.input(id), output: store.output(id),
                                                             plan: job.plan, geometry: geometry, progress: progress)
            let outputs = try result.files.map { name -> FileInfo in
                let url = store.output(id).appendingPathComponent(name)
                let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
                return FileInfo(name: name, size: size, sha256: try Checksum.sha256(of: url))
            }
            let report = QualityReport(
                imagesReceived: job.receivedFiles.filter { $0.hasPrefix(CaptureLayout.images + "/") }.count,
                imagesUsed: result.imagesUsed, imagesDiscardedBlurry: result.imagesDiscarded,
                detail: job.plan.detail, textureSize: result.textureSize, triangles: result.triangles, dimensions: result.dimensions,
                processingSeconds: Date().timeIntervalSince(started), station: stationName, notes: result.notes)
            var finalReport = report
            finalReport.boundsMin = result.boundsMin
            finalReport.boundsMax = result.boundsMax
            finalReport.adjustment = geometry == nil ? nil : job.adjustment
            finalReport.printAnalysis = result.printAnalysis
            job = (try? store.load(id)) ?? job
            // Die Abdeckung hängt an den Fotos, nicht an der Nachbearbeitung — vom ersten Lauf übernehmen.
            finalReport.coverage = result.coverage ?? job.report?.coverage
            if job.originalBoundsMin == nil, geometry == nil {
                job.originalBoundsMin = result.boundsMin
                job.originalBoundsMax = result.boundsMax
                job.alignment = result.alignment
            }
            job.stage = .finished
            job.fraction = 1
            job.finishedAt = Date()
            job.report = finalReport
            job.outputs = outputs
            try store.save(job)
            // Eingangsbilder bleiben bis zum Aufräumen (`CleanupPolicy.refineWindow`) für die Nachbearbeitung.
            await broadcast(.jobFinished(jobID: id, report: finalReport, files: outputs), job: id)
        } catch {
            stationLog.error("Auftrag \(id, privacy: .public) fehlgeschlagen: \(error.localizedDescription, privacy: .public)")
            job = (try? store.load(id)) ?? job
            job.stage = .failed
            job.failureReason = error.localizedDescription
            job.finishedAt = Date()
            try? store.save(job)
            await broadcast(.jobFailed(jobID: id, reason: error.localizedDescription), job: id)
        }
    }

    private func reportProgress(_ id: UUID, stage: JobStage, fraction: Double) async {
        guard var job = try? store.load(id), job.stage != .finished, job.stage != .failed else { return }
        job.stage = stage
        job.fraction = fraction
        try? store.save(job)
        guard shouldSendProgress(id) || fraction >= 1 else { return }
        await broadcast(.progress(jobID: id, stage: stage, fraction: fraction), job: id)
    }

    /// Höchstens zwei Fortschrittsmeldungen pro Sekunde je Auftrag.
    private func shouldSendProgress(_ id: UUID) -> Bool {
        let now = Date()
        if let last = lastProgressSent[id], now.timeIntervalSince(last) < 0.5 { return false }
        lastProgressSent[id] = now
        return true
    }

    // MARK: - Hilfen

    /// Zuschnitt und Transformation für einen Nachbearbeitungslauf, `nil` für den ersten Lauf.
    static func geometry(for job: JobState) throws -> ModelAdjustment.Geometry? {
        guard let adjustment = job.adjustment else { return nil }
        guard let lo = job.originalBoundsMin, let hi = job.originalBoundsMax, lo.count == 3, hi.count == 3 else {
            throw StationError.missingBounds
        }
        return try adjustment.geometry(min: SIMD3(lo[0], lo[1], lo[2]), max: SIMD3(hi[0], hi[1], hi[2]),
                                       base: job.alignment ?? .identity)
    }

    private func subscribe(_ conn: FramedConnection, to id: UUID) {
        subscribers[id, default: [:]][ObjectIdentifier(conn)] = conn
    }

    private func receiver(for id: UUID, key: ObjectIdentifier) throws -> UploadReceiver {
        if let r = receivers[key]?[id] { return r }
        guard store.exists(id) else { throw StationError.unknownJob }
        let r = UploadReceiver(directory: store.input(id))
        receivers[key, default: [:]][id] = r
        return r
    }

    private func broadcast(_ message: ScanMessage, job id: UUID) async {
        for conn in subscribers[id]?.values ?? [:].values {
            do { try await conn.send(message) } catch {
                stationLog.info("Abonnent nicht erreichbar: \(error.localizedDescription, privacy: .public)")
                subscribers[id]?[ObjectIdentifier(conn)] = nil
            }
        }
    }

    private func sendState(_ job: JobState, to conn: FramedConnection) async throws {
        switch job.stage {
        case .finished:
            guard let report = job.report else { throw StationError.unknownJob }
            try await conn.send(.jobFinished(jobID: job.id, report: report, files: job.outputs))
        case .failed:
            try await conn.send(.jobFailed(jobID: job.id, reason: job.failureReason ?? L("Unbekannter Fehler")))
        default:
            try await conn.send(.progress(jobID: job.id, stage: job.stage, fraction: job.fraction))
        }
    }

    private func sendFile(_ url: URL, info: FileInfo, job: UUID, from start: Int64 = 0,
                          over conn: FramedConnection) async throws {
        try await conn.send(.fileBegin(jobID: job, file: info))
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(start))
        var offset = start
        while let chunk = try handle.read(upToCount: FrameCodec.chunkBytes), !chunk.isEmpty {
            try await conn.send(.fileChunk(jobID: job, name: info.name, offset: offset), payload: chunk)
            offset += Int64(chunk.count)
        }
        try await conn.send(.fileEnd(jobID: job, name: info.name))
    }
}

public enum StationError: Error, LocalizedError {
    case unexpectedMessage
    case unknownJob
    case missingBounds
    case noSlicer
    case modelGone
    case openFailed(Int32)
    case invalidSearch
    case noIdentifier
    case unknownModel(String)
    case notAPhoto

    public var errorDescription: String? {
        switch self {
        case .unexpectedMessage: L("Unerwartete Nachricht")
        case .unknownJob: L("Unbekannter Auftrag")
        case .missingBounds: L("Zum Originalmodell fehlen die Maße — bitte einmal ohne Nachbearbeitung neu berechnen")
        case .noSlicer: L("Diese Station kann keine Dateien öffnen")
        case .invalidSearch: L("Suchbegriff leer oder zu lang")
        case .noIdentifier: L("Die Fotoerkennung ist auf dieser Station ausgeschaltet")
        case .unknownModel(let name): L("Dieses Bildmodell gibt es in Ollama auf dem Mac nicht: \(name)")
        case .notAPhoto: L("Kein JPEG-Foto erhalten")
        case .openFailed(let code): L("Öffnen auf dem Mac fehlgeschlagen (Code \(code)) — ist das Druckprogramm aus der config.json installiert?")
        case .modelGone: L("Das Modell liegt nicht mehr auf dem Mac (Scan abgeschlossen). Über „Teilen“ → AirDrop an den Mac schicken.")
        }
    }
}
