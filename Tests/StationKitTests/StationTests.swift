// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ModelIO
import CoreVideo
import CoreImage
import ImageIO
import Testing
import ReplicamCore
import ReplicamTransport
@testable import StationKit

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("replicam-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Empfang")
struct UploadReceiverTests {
    let dir = temporaryDirectory()

    func info(_ name: String, _ data: Data) -> FileInfo {
        FileInfo(name: name, size: Int64(data.count), sha256: Checksum.sha256(of: data))
    }

    @Test func writesFileInChunks() throws {
        let data = Data((0..<3000).map { UInt8($0 % 251) })
        let r = UploadReceiver(directory: dir)
        try r.begin(info("images/a.heic", data))
        try r.chunk(name: "images/a.heic", offset: 0, data: data.prefix(1000))
        try r.chunk(name: "images/a.heic", offset: 1000, data: data.dropFirst(1000))
        try r.end(name: "images/a.heic")
        #expect(try Data(contentsOf: dir.appendingPathComponent("images/a.heic")) == data)
        #expect(r.completed == ["images/a.heic"])
    }

    @Test func rejectsTraversal() {
        let r = UploadReceiver(directory: dir)
        #expect(throws: UploadError.unsafePath(.traversal)) {
            try r.begin(FileInfo(name: "../evil", size: 1, sha256: ""))
        }
    }

    @Test func rejectsGapAndRemovesPartial() throws {
        let data = Data(repeating: 1, count: 100)
        let r = UploadReceiver(directory: dir)
        try r.begin(info("x.bin", data))
        #expect(throws: UploadError.unexpectedOffset(expected: 0, got: 50)) {
            try r.chunk(name: "x.bin", offset: 50, data: data)
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("x.bin").path))
    }

    @Test func rejectsOversizeAndBadChecksum() throws {
        let data = Data(repeating: 2, count: 10)
        let r = UploadReceiver(directory: dir)
        try r.begin(info("a.bin", data))
        #expect(throws: UploadError.tooLarge("a.bin")) {
            try r.chunk(name: "a.bin", offset: 0, data: data + Data([0]))
        }
        try r.begin(FileInfo(name: "b.bin", size: 10, sha256: "falsch"))
        try r.chunk(name: "b.bin", offset: 0, data: data)
        #expect(throws: UploadError.checksumMismatch("b.bin")) { try r.end(name: "b.bin") }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("b.bin").path))
    }

    @Test func incompleteFileIsRejected() throws {
        let r = UploadReceiver(directory: dir)
        try r.begin(FileInfo(name: "c.bin", size: 10, sha256: ""))
        try r.chunk(name: "c.bin", offset: 0, data: Data(count: 5))
        #expect(throws: UploadError.sizeMismatch("c.bin")) { try r.end(name: "c.bin") }
    }
}

@Suite("Schärfefilter")
struct SharpnessFilterTests {
    @Test func smallSeriesIsUntouched() {
        #expect(SharpnessFilter.select(scores: [0, 0, 0]).discard.isEmpty)
    }

    @Test func discardsOnlyClearOutliers() {
        var scores = Array(repeating: 0.01, count: 20)
        scores[3] = 0.0001
        scores[7] = 0.0002
        let d = SharpnessFilter.select(scores: scores)
        #expect(d.discard == [3, 7])
        #expect(d.keep.count == 18)
    }

    @Test func neverDiscardsMoreThanCap() {
        var scores = Array(repeating: 0.01, count: 20)
        for i in 0..<10 { scores[i] = 0.00001 }
        #expect(SharpnessFilter.select(scores: scores).discard.count == 3) // 15 % von 20
    }

    @Test func uniformlySoftSeriesStays() {
        // Alles weich, aber gleichmäßig: nichts liegt deutlich unter dem Median.
        let scores = Array(repeating: 0.0005, count: 30)
        #expect(SharpnessFilter.select(scores: scores).discard.isEmpty)
    }
}

@Suite("Auftragsablage")
struct JobStoreTests {
    @Test func persistsAndPurges() throws {
        let store = try JobStore(root: temporaryDirectory())
        let plan = ReconstructionPlanner.plan(kind: .object, imageCount: 30, tuning: .init(), options: .init())
        var old = JobState(id: UUID(), plan: plan, expectedImages: 30)
        old.finishedAt = Date().addingTimeInterval(-10 * 86400)
        try store.create(old)
        let fresh = JobState(id: UUID(), plan: plan, expectedImages: 30)
        try store.create(fresh)
        #expect(try store.load(fresh.id) == fresh)
        #expect(store.purge() == [old.id])
        #expect(store.all().map(\.id) == [fresh.id])
    }
}

@Suite("Rekonstruktions-Einstellungen")
struct ReconstructorConfigTests {
    @Test func textureSizeMapping() {
        #expect(PhotogrammetryReconstructor.textureDimension(8192) == .eightK)
        #expect(PhotogrammetryReconstructor.textureDimension(16384) == .sixteenK)
        #expect(PhotogrammetryReconstructor.textureDimension(1024) == .oneK)
    }

    /// Regression: Ohne Box ignoriert die Photogrammetrie Drehung und Maßstab — Räume blieben
    /// schief, eine reine Maßstabskorrektur wirkungslos.
    @Test func transformAlwaysTravelsWithABox() {
        let g = PhotogrammetryReconstructor.photogrammetryGeometry(
            ModelAdjustment.Geometry(transform: Similarity(scale: 2)))
        let box = g.bounds
        #expect(box.min == SIMD3(repeating: -PhotogrammetryReconstructor.uncroppedExtent))
        #expect(box.max == SIMD3(repeating: PhotogrammetryReconstructor.uncroppedExtent))
        #expect(g.transform.scale == SIMD3(repeating: 2))
    }

    @Test func planIsTranslated() {
        let plan = ReconstructionPlanner.plan(kind: .room, imageCount: 300, tuning: .init(),
                                              options: .init(preset: .maximum, quadMesh: true))
        let c = PhotogrammetryReconstructor.configuration(for: plan, checkpoint: URL(fileURLWithPath: "/tmp/x"))
        #expect(c.ignoreBoundingBox)
        #expect(!c.isObjectMaskingEnabled)
        #expect(c.sampleOrdering == .sequential)
        #expect(c.meshPrimitive == .quad)
        #expect(c.customDetailSpecification.maximumPolygonCount == 2_000_000)
        #expect(c.customDetailSpecification.maximumTextureDimension == .eightK)
    }

    @Test func depthBufferKeepsValues() throws {
        let depth = DepthMap(width: 3, height: 2, meters: [0.5, 1, 1.5, 2, 2.5, 3])
        let buffer = try #require(FrameSampleLoader.depthBuffer(depth))
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let row1 = CVPixelBufferGetBaseAddress(buffer)!.advanced(by: CVPixelBufferGetBytesPerRow(buffer))
            .assumingMemoryBound(to: Float32.self)
        #expect(row1[2] == 3)
    }
}

@Suite("Export")
struct ExportTests {
    @Test func exportsPrintFormatsAndMeasures() throws {
        let dir = temporaryDirectory()
        let source = dir.appendingPathComponent("model.usda")
        let box = MDLMesh(boxWithExtent: [0.1, 0.2, 0.3], segments: [1, 1, 1], inwardNormals: false,
                          geometryType: .triangles, allocator: nil)
        let asset = MDLAsset(); asset.add(box)
        try asset.export(to: source)

        let written = try ModelExporter.export(usdz: source, formats: [.usdz, .stl, .ply, .obj], to: dir)
        #expect(written.contains("model.stl"))
        #expect(written.contains("model.ply"))
        #expect(written.contains("model.obj"))
        for name in written {
            let size = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(name).path)[.size] as? Int
            #expect((size ?? 0) > 0, "\(name) ist leer")
        }
        #expect(ModelExporter.measure(source).triangles == 12)
        let d = try #require(ModelExporter.dimensions(of: source))
        #expect(abs(d.width - 0.1) < 1e-4 && abs(d.height - 0.2) < 1e-4 && abs(d.depth - 0.3) < 1e-4)
    }
}

@Suite("Kopplungs-QR")
struct TerminalQRTests {
    /// Der erzeugte Code muss sich wieder lesen lassen — sonst scheitert das Koppeln.
    @Test func qrDecodesToPairingURL() throws {
        let secret = try PairingSecret.generate(station: "Test MacBook Pro")
        let modules = try #require(TerminalQR.modules(for: secret.pairingURL))
        let scale = 8, border = 4
        let side = (modules.count + 2 * border) * scale
        var px = [UInt8](repeating: 255, count: side * side)
        for (y, row) in modules.enumerated() {
            for (x, dark) in row.enumerated() where dark {
                for dy in 0..<scale {
                    for dx in 0..<scale { px[((y + border) * scale + dy) * side + (x + border) * scale + dx] = 0 }
                }
            }
        }
        let provider = CGDataProvider(data: Data(px) as CFData)!
        let cg = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)!
        let found = detector.features(in: CIImage(cgImage: cg)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(found == [secret.pairingURL])
        #expect(try PairingSecret.parse(found[0]) == secret)
    }

    @Test func terminalRenderingHasEvenLines() throws {
        let text = try #require(TerminalQR.render("replicam://pair?v=1"))
        let lines = text.split(separator: "\n")
        #expect(lines.count > 10)
        #expect(Set(lines.map(\.count)).count == 1)
    }
}

@Suite("OBJ-Texturen")
struct MTLTests {
    /// Regression: Beim Härtetest fehlte Texture_diffuseColor.png in der Ergebnisliste —
    /// das OBJ kam auf dem iPhone ohne Farbe an.
    @Test func texturesFromMTLAreListed() {
        let mtl = """
        newmtl Texture
        \tmap_Kd Texture_diffuseColor.png
        \tmap_bump Texture_normal.png
        \tKd 0.18 0.18 0.18
        \tmap_Ka ../../etc/passwd
        """
        #expect(ModelExporter.textureFiles(inMTL: mtl) == ["Texture_diffuseColor.png", "Texture_normal.png"])
    }
}

@Suite("Foto fürs Bildmodell")
struct PhotoDownscaleTests {
    /// Regression: Ein 4800-px-Foto ließ Ollama abstürzen — die Station verkleinert selbst.
    @Test func largePhotosAreDownscaledBeforeTheModel() throws {
        let big = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 4800, height: 3600))
        let context = CIContext()
        let jpeg = try #require(context.jpegRepresentation(of: big, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
        let small = try OllamaPartIdentifier.downscaled(jpeg)
        let source = try #require(CGImageSourceCreateWithData(small as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == OllamaPartIdentifier.maxPixels)
        #expect(throws: OllamaPartIdentifier.IdentifyError.self) { try OllamaPartIdentifier.downscaled(Data("no image".utf8)) }
    }
}

@Suite("Station-Einstellungen")
struct StationSettingsTests {
    @Test func missingFileGivesDefaults() throws {
        let s = try StationSettings.load(from: temporaryDirectory().appendingPathComponent("config.json"))
        #expect(s == StationSettings())
        #expect(s.port == stationDefaultPort)
    }

    @Test func partialFileKeepsOtherDefaults() throws {
        let file = temporaryDirectory().appendingPathComponent("config.json")
        try Data(#"{"visionModel": "", "slicerBundleID": "com.prusa3d.slic3r"}"#.utf8).write(to: file)
        let s = try StationSettings.load(from: file)
        #expect(s.identifier == nil)  // leer = Fotoerkennung aus
        #expect(s.slicerBundleID == "com.prusa3d.slic3r")
        #expect(s.ollamaURL == StationSettings().ollamaURL)
    }

    @Test func brokenFileIsAnErrorNotSilentlyIgnored() throws {
        let file = temporaryDirectory().appendingPathComponent("config.json")
        try Data("{".utf8).write(to: file)
        #expect(throws: (any Error).self) { try StationSettings.load(from: file) }
    }
}

@Suite("Datenschutz Bildmodell")
struct ExternalModelTests {
    @Test(arguments: ["http://127.0.0.1:11434", "http://localhost:11434", "http://[::1]:11434"])
    func loopbackStaysOnThisMac(url: String) throws {
        #expect(OllamaPartIdentifier.foreignHost(try #require(URL(string: url))) == nil)
    }

    @Test(arguments: ["http://192.168.1.20:11434", "https://ollama.com", "http://127.0.0.1.example.com"])
    func otherHostsAreForeign(url: String) throws {
        #expect(OllamaPartIdentifier.foreignHost(try #require(URL(string: url))) != nil)
    }

    @Test func cloudModelsAreRecognisedBehindTheLocalAddress() {
        let empty = Data("{}".utf8)
        #expect(OllamaPartIdentifier.cloudHost(model: "alias", show: Data(#"{"remote_host": "https://ollama.com:443"}"#.utf8)) == "https://ollama.com:443")
        #expect(OllamaPartIdentifier.cloudHost(model: "big:cloud", show: empty) != nil)
        #expect(OllamaPartIdentifier.cloudHost(model: "big:480b-cloud", show: empty) != nil)
        #expect(OllamaPartIdentifier.cloudHost(model: "qwen4:35b-a3b-nvfp4", show: empty) == nil)
    }
}

@Suite("Modellauswahl")
struct VisionModelCatalogTests {
    static let tags = Data(#"""
    {"models": [
      {"name": "text:7b", "capabilities": ["completion"]},
      {"name": "eye:9b", "capabilities": ["completion", "vision"]},
      {"name": "big:cloud", "capabilities": ["vision"], "remote_host": "https://ollama.com:443", "remote_model": "big"}
    ]}
    """#.utf8)

    @Test func listsOnlyVisionModelsAndMarksCloud() throws {
        #expect(try OllamaModelCatalog.parse(Self.tags, foreignHost: nil)
                == [VisionModel(name: "big:cloud", destination: "https://ollama.com:443"), VisionModel(name: "eye:9b")])
    }

    @Test func everythingIsExternalOnAForeignHost() throws {
        #expect(try OllamaModelCatalog.parse(Self.tags, foreignHost: "192.168.1.20").allSatisfy { $0.destination == "192.168.1.20" })
    }

    @Test func choiceIsSavedAndKeepsOtherSettings() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/config.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var settings = StationSettings()
        settings.slicerBundleID = "org.example.slicer"
        try settings.save(to: file)
        let catalog = OllamaModelCatalog(settingsFile: file)
        #expect(try catalog.select("eye:9b") != nil)
        #expect(try catalog.selected() == "eye:9b")
        #expect(try StationSettings.load(from: file).slicerBundleID == "org.example.slicer")
        #expect(try catalog.select("") == nil)
    }
}
