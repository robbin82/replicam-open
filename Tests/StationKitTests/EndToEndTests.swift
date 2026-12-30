// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Network
import Testing
import ReplicamCore
import ReplicamTransport
@testable import StationKit

/// Ersetzt die Photogrammetrie: „rechnet“ kurz und legt ein Modell ab.
struct FakeReconstructor: Reconstructor {
    var fail: String?
    let geometries = GeometryRecorder()

    func reconstruct(input: URL, output: URL, plan: ReconstructionPlan, geometry: ModelAdjustment.Geometry?,
                     progress: @escaping ProgressHandler) async throws -> ReconstructionResult {
        if let fail { throw ReconstructionError.failed(fail) }
        geometries.add(geometry)
        let images = try FileManager.default.contentsOfDirectory(atPath: input.appendingPathComponent("images").path)
        for step in 1...4 {
            progress(.reconstructing, Double(step) / 4)
            try await Task.sleep(for: .milliseconds(20))
        }
        // Größer als ein Übertragungsstück, damit die Stückelung beim Download greift.
        let model = Data((0..<(FrameCodec.chunkBytes + 12345)).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try model.write(to: output.appendingPathComponent("model.usdz"))
        try Data("solid x\nendsolid x\n".utf8).write(to: output.appendingPathComponent("model.stl"))
        return ReconstructionResult(files: ["model.usdz", "model.stl"],
                                    dimensions: Dimensions(width: 0.1, height: 0.2, depth: 0.3),
                                    imagesUsed: images.count, imagesDiscarded: 0, notes: [],
                                    boundsMin: [-0.05, 0, -0.15], boundsMax: [0.05, 0.2, 0.15])
    }
}

final class FakeCatalog: VisionModelCatalog, @unchecked Sendable {
    private let lock = NSLock()
    private var name = "local"
    func models() async throws -> [VisionModel] {
        [VisionModel(name: "big:cloud", destination: "example.com"), VisionModel(name: "local")]
    }
    func selected() throws -> String { lock.withLock { name } }
    func select(_ name: String) throws -> (any PartIdentifier)? {
        lock.withLock { self.name = name }
        return name.isEmpty ? nil : FakeIdentifier(destination: name == "big:cloud" ? "example.com" : nil)
    }
}

struct FakeIdentifier: PartIdentifier {
    var destination: String?
    func externalDestination() async throws -> String? { destination }
    func identify(jpeg: Data) async throws -> PartIdentification {
        Self.answer
    }
    static let answer = PartIdentification(object: "Rosette", searchTerms: ["ceiling medallion"])
}

final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Double] = []
    func add(_ v: Double) { lock.withLock { items.append(v) } }
    var values: [Double] { lock.withLock { items } }
}

final class GeometryRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ModelAdjustment.Geometry?] = []
    func add(_ g: ModelAdjustment.Geometry?) { lock.withLock { items.append(g) } }
    var values: [ModelAdjustment.Geometry?] { lock.withLock { items } }
}

/// Komplettablauf iPhone ↔ Mac über echtes TLS auf Loopback, nur ohne Kamera und Photogrammetrie.
@Suite("Ende-zu-Ende", .serialized, .timeLimit(.minutes(1)))
struct EndToEndTests {
    func makeCapture(images: Int) throws -> URL {
        let dir = temporaryDirectory()
        let imgDir = dir.appendingPathComponent(CaptureLayout.images)
        try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)
        for i in 0..<images {
            try Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 + i) })
                .write(to: dir.appendingPathComponent(CaptureLayout.imagePath(i)))
        }
        return dir
    }

    func startStation(_ reconstructor: some Reconstructor, slicerFolder: URL? = nil,
                      opened: ProgressRecorder? = nil, identifier: (any PartIdentifier)? = FakeIdentifier(),
                      catalog: (any VisionModelCatalog)? = nil) async throws -> (StationListener, UInt16, JobStore, PairingSecret) {
        let secret = try PairingSecret.generate(station: "Test-Mac")
        let store = try JobStore(root: temporaryDirectory())
        let server = StationServer(stationName: secret.station, store: store, reconstructor: reconstructor,
                                   slicerFolder: slicerFolder, openInSlicer: { _ in opened?.add(1) },
                                   openURL: { url in opened?.add(url.host == "makerworld.com" ? 2 : -1) },
                                   identifier: identifier, catalog: catalog)
        let listener = try StationListener(secret: secret, advertise: false)
        let port = try await listener.start { conn in Task { await server.serve(conn) } }
        return (listener, port, store, secret)
    }

    func client(_ secret: PairingSecret, _ port: UInt16) -> StationClient {
        StationClient(connection: FramedConnection(
            endpoint: .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!), secret: secret))
    }

    @Test func fullScanRoundTrip() async throws {
        let (listener, port, store, secret) = try await startStation(FakeReconstructor())
        defer { listener.stop() }
        let capture = try makeCapture(images: 25)
        let job = UUID()
        let plan = ReconstructionPlanner.plan(kind: .object, imageCount: 25, tuning: .init(),
                                              options: .init(exports: [.stl]))

        let c = client(secret, port)
        #expect(try await c.connect(device: "Test-iPhone") == "Test-Mac")
        #expect(try await c.submit(jobID: job, plan: plan, captureFolder: capture, progress: { _ in }) == nil)

        let stages = StageRecorder()
        let outcome = try await c.waitForResult(jobID: job) { stage, _ in stages.add(stage) }
        guard case .finished(let report, let files) = outcome else {
            Issue.record("Kein Ergebnis: \(outcome)"); return
        }
        #expect(report.imagesReceived == 25)
        #expect(report.station == "Test-Mac")
        #expect(files.map(\.name) == ["model.usdz", "model.stl"])
        #expect(stages.values.contains(.reconstructing))
        #expect(report.boundsMax == [0.05, 0.2, 0.15])

        let target = temporaryDirectory()
        try await c.download(jobID: job, files: files, to: target, progress: { _ in })
        for f in files {
            #expect(try Checksum.sha256(of: target.appendingPathComponent(f.name)) == f.sha256)
        }
        try await c.acknowledge(jobID: job)
        // Bilder bleiben für die Nachbearbeitung auf dem Mac, bis die Frist abläuft.
        try await Task.sleep(for: .milliseconds(100))
        #expect(FileManager.default.fileExists(atPath: store.input(job).path))
        try await c.release(jobID: job)
        try await waitUntil { !store.exists(job) }
        await c.close()
    }

    @Test func refineRerunsWithCropAndTransformFromOriginalBounds() async throws {
        let fake = FakeReconstructor()
        let (listener, port, _, secret) = try await startStation(fake)
        defer { listener.stop() }
        let job = UUID()
        let plan = ReconstructionPlanner.plan(kind: .turntable, imageCount: 22, tuning: .init(), options: .init())
        let c = client(secret, port)
        _ = try await c.connect(device: "a")
        _ = try await c.submit(jobID: job, plan: plan, captureFolder: try makeCapture(images: 22), progress: { _ in })
        _ = try await c.waitForResult(jobID: job) { _, _ in }
        try await c.acknowledge(jobID: job)

        let adjustment = ModelAdjustment(scale: 1.1, cutBottom: 0.02, yawDegrees: 90)
        try await c.refine(jobID: job, adjustment: adjustment)
        guard case .finished(let report, _) = try await c.waitForResult(jobID: job, progress: { _, _ in }) else {
            Issue.record("Nachbearbeitung lieferte kein Ergebnis"); return
        }
        #expect(report.adjustment == adjustment)
        #expect(fake.geometries.values.count == 2)
        #expect(fake.geometries.values.first! == nil)
        let expected = try adjustment.geometry(min: SIMD3(-0.05, 0, -0.15), max: SIMD3(0.05, 0.2, 0.15))
        #expect(fake.geometries.values.last! == expected)
        await c.close()
    }

    /// Regression: Bildschirm aus → Verbindung weg → der Download begann jedes Mal von vorn.
    @Test func interruptedDownloadResumes() async throws {
        let (listener, port, store, secret) = try await startStation(FakeReconstructor())
        defer { listener.stop() }
        let job = UUID()
        let plan = ReconstructionPlanner.plan(kind: .object, imageCount: 22, tuning: .init(), options: .init())
        let c = client(secret, port)
        _ = try await c.connect(device: "a")
        _ = try await c.submit(jobID: job, plan: plan, captureFolder: try makeCapture(images: 22), progress: { _ in })
        guard case .finished(_, let files) = try await c.waitForResult(jobID: job, progress: { _, _ in }) else {
            Issue.record("Kein Ergebnis"); return
        }
        let usdz = try #require(files.first { $0.name == "model.usdz" })
        let original = try Data(contentsOf: store.output(job).appendingPathComponent(usdz.name))

        // Abgebrochen nach 1000 Bytes, dazu ein Rest eines älteren Modells mit anderer Prüfsumme.
        let target = temporaryDirectory()
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try original.prefix(1000).write(to: target.appendingPathComponent("model.usdz.\(usdz.sha256.prefix(16)).part"))
        try Data("alt".utf8).write(to: target.appendingPathComponent("model.usdz.0000000000000000.part"))

        let first = ProgressRecorder()
        try await c.download(jobID: job, files: files, to: target) { first.add($0) }
        #expect(first.values.first! > 0)  // setzt fort statt bei 0
        for f in files {
            #expect(try Checksum.sha256(of: target.appendingPathComponent(f.name)) == f.sha256)
        }
        #expect(!FileManager.default.fileExists(atPath: target.appendingPathComponent("model.usdz.\(usdz.sha256.prefix(16)).part").path))

        // Alles schon da: nichts mehr übertragen.
        let second = ProgressRecorder()
        try await c.download(jobID: job, files: files, to: target) { second.add($0) }
        #expect(second.values == [Double(usdz.size) / Double(files.reduce(0) { $0 + $1.size }), 1])
        await c.close()
    }

    @Test func opensPrintFileInSlicerUnderTheScanName() async throws {
        let folder = temporaryDirectory()
        let opened = ProgressRecorder()
        let (listener, port, store, secret) = try await startStation(FakeReconstructor(), slicerFolder: folder, opened: opened)
        defer { listener.stop() }
        let job = UUID()
        let plan = ReconstructionPlanner.plan(kind: .object, imageCount: 22, tuning: .init(), options: .init(exports: [.stl]))
        let c = client(secret, port)
        _ = try await c.connect(device: "a")
        _ = try await c.submit(jobID: job, plan: plan, captureFolder: try makeCapture(images: 22), progress: { _ in })
        _ = try await c.waitForResult(jobID: job) { _, _ in }

        let file = try await c.openInSlicer(jobID: job, name: "Halter / links")
        #expect(file == SlicerExport.fileName(scanName: "Halter / links", jobID: job))
        #expect(try Data(contentsOf: folder.appendingPathComponent(file))
                == Data(contentsOf: store.output(job).appendingPathComponent("model.stl")))
        #expect(opened.values.count == 1)

        // Nach dem Abschließen ist das Modell vom Mac weg — verständliche Meldung statt Absturz.
        try await c.release(jobID: job)
        try await waitUntil { !store.exists(job) }
        await #expect(throws: ClientError.self) { _ = try await c.openInSlicer(jobID: job, name: "x") }
        await c.close()
    }

    @Test func searchOpensOnlyKnownSitesOnTheMac() async throws {
        let opened = ProgressRecorder()
        let (listener, port, _, secret) = try await startStation(FakeReconstructor(), opened: opened)
        defer { listener.stop() }
        let c = client(secret, port)
        _ = try await c.connect(device: "a")
        try await c.openSearch(site: .makerWorld, query: "A2V00001")
        #expect(opened.values == [2])
        await #expect(throws: ClientError.self) { try await c.openSearch(site: .makerWorld, query: "  ") }
        await c.close()
    }

    @Test func identifiesPhotosAndRejectsNonJPEG() async throws {
        let (listener, port, _, secret) = try await startStation(FakeReconstructor())
        defer { listener.stop() }
        let c = client(secret, port)
        _ = try await c.connect(device: "Test-iPhone")
        let photo = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        #expect(try await c.identifyPart(jpeg: photo) == .identified(FakeIdentifier.answer))
        await #expect(throws: ClientError.self) { _ = try await c.identifyPart(jpeg: Data("<script>".utf8)) }
        await c.close()
    }

    /// Datenschutz: Ein fremdes Modell bekommt ein Foto erst nach ausdrücklicher Zustimmung.
    @Test func externalModelNeedsConsentBeforeThePhotoIsSent() async throws {
        let (listener, port, _, secret) = try await startStation(FakeReconstructor(),
                                                                 identifier: FakeIdentifier(destination: "big:cloud · example.com"))
        defer { listener.stop() }
        let c = client(secret, port)
        _ = try await c.connect(device: "Test-iPhone")
        let photo = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        #expect(try await c.identifyPart(jpeg: photo) == .needsConsent(destination: "big:cloud · example.com"))
        // Zustimmung zu einem anderen Ziel zählt nicht.
        #expect(try await c.identifyPart(jpeg: photo, accepting: "other · example.org") == .needsConsent(destination: "big:cloud · example.com"))
        #expect(try await c.identifyPart(jpeg: photo, accepting: "big:cloud · example.com") == .identified(FakeIdentifier.answer))
        await c.close()
    }

    @Test func visionModelCanBeChosenFromTheApp() async throws {
        let catalog = FakeCatalog()
        let (listener, port, _, secret) = try await startStation(FakeReconstructor(), catalog: catalog)
        defer { listener.stop() }
        let c = client(secret, port)
        _ = try await c.connect(device: "Test-iPhone")
        #expect(try await c.visionModels().selected == "local")
        let photo = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        // Die Wahl gilt sofort, ohne Neustart der Station.
        #expect(try await c.selectVisionModel("big:cloud").selected == "big:cloud")
        #expect(try await c.identifyPart(jpeg: photo) == .needsConsent(destination: "example.com"))
        await #expect(throws: ClientError.self) { _ = try await c.selectVisionModel("erfunden") }
        #expect(try catalog.selected() == "big:cloud")
        #expect(try await c.selectVisionModel("").selected == "")
        await #expect(throws: ClientError.self) { _ = try await c.identifyPart(jpeg: photo) }
        await c.close()
    }

    @Test func refineAfterImagesAreGoneFailsWithReason() async throws {
        let (listener, port, _, secret) = try await startStation(FakeReconstructor())
        defer { listener.stop() }
        let c = client(secret, port)
        _ = try await c.connect(device: "a")
        let job = UUID()
        try await c.refine(jobID: job, adjustment: .identity)
        guard case .failed(let reason) = try await c.waitForResult(jobID: job, progress: { _, _ in }) else {
            Issue.record("Kein Fehler gemeldet"); return
        }
        #expect(reason.contains("3"))
        await c.close()
    }

    @Test func resubmittingFinishedJobReturnsResultWithoutUpload() async throws {
        let (listener, port, _, secret) = try await startStation(FakeReconstructor())
        defer { listener.stop() }
        let capture = try makeCapture(images: 21)
        let job = UUID()
        let plan = ReconstructionPlanner.plan(kind: .object, imageCount: 21, tuning: .init(), options: .init())

        let first = client(secret, port)
        _ = try await first.connect(device: "a")
        _ = try await first.submit(jobID: job, plan: plan, captureFolder: capture, progress: { _ in })
        _ = try await first.waitForResult(jobID: job) { _, _ in }
        await first.close()

        // App wurde neu gestartet: derselbe Auftrag liefert sofort das Ergebnis.
        let second = client(secret, port)
        _ = try await second.connect(device: "a")
        let again = try await second.submit(jobID: job, plan: plan, captureFolder: capture, progress: { _ in })
        guard case .finished = again else { Issue.record("Erwartet: fertiges Ergebnis, erhalten \(String(describing: again))"); return }
        await second.close()
    }

    @Test func failureIsReported() async throws {
        let (listener, port, _, secret) = try await startStation(FakeReconstructor(fail: "zu wenig Überlappung"))
        defer { listener.stop() }
        let c = client(secret, port)
        _ = try await c.connect(device: "a")
        let job = UUID()
        let plan = ReconstructionPlanner.plan(kind: .room, imageCount: 20, tuning: .init(), options: .init())
        _ = try await c.submit(jobID: job, plan: plan, captureFolder: try makeCapture(images: 20), progress: { _ in })
        let outcome = try await c.waitForResult(jobID: job) { _, _ in }
        guard case .failed(let reason) = outcome else { Issue.record("Fehler nicht gemeldet"); return }
        #expect(reason.contains("zu wenig Überlappung"))
        await c.close()
    }

    @Test func wrongProtocolVersionIsRefused() async throws {
        let (listener, port, _, secret) = try await startStation(FakeReconstructor())
        defer { listener.stop() }
        let conn = FramedConnection(endpoint: .hostPort(host: "127.0.0.1", port: .init(rawValue: port)!), secret: secret)
        try await conn.start()
        try await conn.send(.hello(protocolVersion: 999, device: "alt"))
        var it = conn.frames.makeAsyncIterator()
        guard case .error(let text)? = try await it.next()?.message else { Issue.record("Kein Fehler"); return }
        #expect(text.contains("\(scanProtocolVersion)"))
    }
}

final class StageRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stages: [JobStage] = []
    func add(_ s: JobStage) { lock.withLock { stages.append(s) } }
    var values: [JobStage] { lock.withLock { stages } }
}

func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { Issue.record("Bedingung nicht erreicht"); return }
        try await Task.sleep(for: .milliseconds(20))
    }
}
