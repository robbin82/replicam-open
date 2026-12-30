// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import RealityKit
import ModelIO
import CoreMotion
import CoreImage
import CoreVideo
import ReplicamCore

public struct ReconstructionResult: Sendable, Equatable {
    /// Erzeugte Modelldateien, relativ zum Ausgabeordner, USDZ zuerst.
    public var files: [String]
    public var dimensions: Dimensions?
    public var textureSize: Int? = nil
    public var triangles: Int? = nil
    public var imagesUsed: Int
    public var imagesDiscarded: Int
    public var notes: [String]
    public var boundsMin: [Double]? = nil
    public var boundsMax: [Double]? = nil
    public var printAnalysis: PrintAnalysis? = nil
    public var coverage: CoverageMap? = nil
    /// Ausrichtung des ersten Laufs (Räume) — Basis für spätere Nachbearbeitung.
    public var alignment: Similarity? = nil
}

public typealias ProgressHandler = @Sendable (JobStage, Double) -> Void

/// Austauschbar, damit der Server ohne echte Photogrammetrie testbar ist.
public protocol Reconstructor: Sendable {
    /// `geometry`: Zuschnitt und Transformation beim Nachbearbeiten, `nil` beim ersten Lauf.
    func reconstruct(input: URL, output: URL, plan: ReconstructionPlan, geometry: ModelAdjustment.Geometry?,
                     progress: @escaping ProgressHandler) async throws -> ReconstructionResult
}

public enum ReconstructionError: Error, LocalizedError {
    case unsupportedHardware
    case noImages
    case tooFewImages(Int)
    case failed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unsupportedHardware: L("Dieser Mac unterstützt keine Photogrammetrie")
        case .noImages: L("Keine Bilder im Auftrag")
        case .tooFewImages(let n): L("Nur \(n) brauchbare Bilder — für ein Modell sind mindestens 20 nötig")
        case .failed(let s): L("Rekonstruktion fehlgeschlagen: \(s)")
        case .cancelled: L("Rekonstruktion abgebrochen")
        }
    }
}

/// Apple-Photogrammetrie (RealityKit) auf dem Mac.
public struct PhotogrammetryReconstructor: Reconstructor {
    public static let minimumImages = 20
    public static let modelName = "model"

    public init() {}

    public func reconstruct(input: URL, output: URL, plan: ReconstructionPlan, geometry: ModelAdjustment.Geometry?,
                            progress: @escaping ProgressHandler) async throws -> ReconstructionResult {
        guard PhotogrammetrySession.isSupported else { throw ReconstructionError.unsupportedHardware }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        progress(.filtering, 0)
        let selection = try filterImages(input: input, kind: plan.kind)
        guard selection.kept.count >= Self.minimumImages else {
            throw ReconstructionError.tooFewImages(selection.kept.count)
        }
        progress(.filtering, 1)

        let config = Self.configuration(for: plan, checkpoint: output.appendingPathComponent(".checkpoint"))
        func makeSession() throws -> PhotogrammetrySession {
            guard plan.kind.hasFrameFiles else {
                return try PhotogrammetrySession(input: input.appendingPathComponent(CaptureLayout.images),
                                                 configuration: config)
            }
            let samples = selection.kept.lazy.compactMap { FrameSampleLoader.sample(index: $0, root: input) }
            return try PhotogrammetrySession(input: samples, configuration: config)
        }

        var notes: [String] = []
        var geometry = geometry
        var alignment: Similarity?
        // Vorarbeit bei Räumen belegt den ersten Teil des Fortschrittsbalkens.
        var progressOffset = 0.0
        // Eine Sitzung für alles: Posen, Bodensuche und Modell müssen im selben Koordinatensystem
        // liegen. Getrennte Sitzungen mit gemeinsamem Checkpoint ergaben je ein anderes
        // System (Maßstab der Posen 0,057 / 0,76 / 0,96 zwischen Läufen) — die Ausrichtung passte dann
        // nicht zum Modell. In einer Sitzung nacheinander angefragt, stimmt es (gemessen).
        let session = try makeSession()
        // Räume beim ersten Lauf aufrichten und in echte Meter bringen: erst die Kameraposen
        // berechnen, dann an ARKit ausrichten und zuletzt den Boden in einem schnellen
        // Vorschaumodell suchen und waagerecht legen.
        if plan.kind == .room, geometry == nil {
            var base = Similarity.identity
            let result = try await Self.roomAlignment(session: session, input: input, progress: progress)
            if let result, result.isReliable {
                base = result.transform
                if result.isPartial {
                    notes.append(L("Ausgerichtet an \(result.inliers) von \(result.total) Kamerapositionen — die Photogrammetrie hat den Raum in Teilstücke zerlegt, Bereiche können versetzt sein. Ruhiger und mit mehr Überlappung aufnehmen."))
                }
            }
            let level = try await Self.floorLeveling(session: session, base: base, output: output,
                                                     progress: progress)
            if let level {
                base = base.then(level.transform)
                notes.append(L("Boden waagerecht gelegt (\(L10n.decimal(level.tiltDegrees, digits: 1))° Neigung korrigiert)."))
            } else if result?.isReliable != true {
                let detail = result.map { L(" (Posen weichen um \(Int(($0.residual * 100).rounded())) % ab)") } ?? ""
                notes.append(L("Raum konnte nicht an der Schwerkraft ausgerichtet werden\(detail) — Modell evtl. schief."))
            }
            if base != .identity {
                alignment = base
                geometry = ModelAdjustment.Geometry(transform: base)
            }
            progressOffset = 0.5
        }

        let usdz = output.appendingPathComponent("\(Self.modelName).usdz")
        try? FileManager.default.removeItem(at: usdz)
        var requests: [PhotogrammetrySession.Request] = [
            .modelFile(url: usdz, detail: Self.detail(plan.detail), geometry: geometry.map(Self.photogrammetryGeometry))]
        // Kamerapositionen nur beim ersten Lauf und nur, wo +y wirklich oben ist: Bei der
        // Objektaufnahme kennt die Photogrammetrie die Schwerkraft, am Drehteller dreht sich das
        // Objekt, im Raum steht die Kamera innen — dort sagt eine Richtungskarte nichts.
        let wantsCoverage = geometry == nil && plan.kind == .object
        if wantsCoverage { requests.append(.poses) }
        try session.process(requests: requests)
        var cameraPositions: [SIMD3<Double>] = []

        var skipped = 0
        outputLoop: for try await event in session.outputs {
            switch event {
            case .requestProgress(_, let fraction):
                progress(.reconstructing, progressOffset + fraction * (1 - progressOffset))
            case .requestError(_, let error):
                throw ReconstructionError.failed(String(describing: error))
            case .processingCancelled:
                throw ReconstructionError.cancelled
            case .invalidSample(let id, let reason):
                stationLog.warning("Ungültiges Bild \(id): \(reason, privacy: .public)")
                skipped += 1
            case .skippedSample:
                skipped += 1
            case .automaticDownsampling:
                notes.append(L("Bilder wurden wegen Speichermangel automatisch verkleinert — mehr RAM bringt mehr Detail."))
            case .stitchingIncomplete:
                notes.append(L("Nicht alle Bilder ließen sich verbinden. Beim nächsten Mal mehr Überlappung zwischen den Bildern."))
            case .requestComplete(_, .poses(let poses)):
                cameraPositions = poses.posesBySample.values.map { SIMD3<Double>($0.translation) }
            case .processingComplete:
                break outputLoop
            default:
                continue
            }
        }
        if skipped > 0 { notes.append(L("\(skipped) Bilder wurden von der Rekonstruktion übersprungen.")) }
        // Checkpoint bleibt bis zum Aufräumen: Nachbearbeitung setzt dort an statt bei null.

        progress(.exporting, 0)
        var files = ["\(Self.modelName).usdz"]
        files += try ModelExporter.export(usdz: usdz, formats: plan.exports.filter { $0 != .stl }, to: output)
        var printAnalysis: PrintAnalysis?
        if plan.exports.contains(.stl) {
            let name = "\(Self.modelName).stl"
            printAnalysis = try ModelExporter.writePrintableSTL(usdz: usdz, flatBottom: plan.kind.isObject,
                                                                to: output.appendingPathComponent(name))
            files.append(name)
        }
        progress(.exporting, 1)

        // Bei jedem ersten Raumlauf, auch ohne Ausrichtung: Ein zerfallenes Modell (gemessen:
        // 55 von 136 Bildern übersprungen, 11 m „hoch“) soll auffallen.
        if plan.kind == .room, alignment != nil || geometry == nil,
           let warning = FloorLeveling.verdict(ModelExporter.triangleMesh(of: MDLAsset(url: usdz))) {
            stationLog.warning("Schlusskontrolle Raum: \(warning, privacy: .public)")
            notes.append(warning)
        }
        let measured = ModelExporter.measure(usdz)
        let box = MDLAsset(url: usdz).boundingBox
        let center = SIMD3<Double>((box.minBounds + box.maxBounds) / 2)
        if wantsCoverage, cameraPositions.isEmpty {
            notes.append(L("Kamerapositionen nicht verfügbar — keine Abdeckungskarte."))
        }
        return ReconstructionResult(files: files,
                                    dimensions: ModelExporter.dimensions(of: usdz),
                                    textureSize: measured.textureSize,
                                    triangles: measured.triangles,
                                    imagesUsed: selection.kept.count - skipped,
                                    imagesDiscarded: selection.discarded,
                                    notes: notes,
                                    boundsMin: [box.minBounds.x, box.minBounds.y, box.minBounds.z].map(Double.init),
                                    boundsMax: [box.maxBounds.x, box.maxBounds.y, box.maxBounds.z].map(Double.init),
                                    printAnalysis: printAnalysis,
                                    coverage: cameraPositions.isEmpty ? nil
                                        : CoverageMap(cameraPositions: cameraPositions, center: center),
                                    alignment: alignment)
    }

    /// Kameraposen der Photogrammetrie gegen die ARKit-Posen aus `meta/` abgleichen.
    static func roomAlignment(session: PhotogrammetrySession, input: URL,
                              progress: @escaping ProgressHandler) async throws -> RoomAlignment.Result? {
        try session.process(requests: [.poses])
        var poses: [Int: (rotation: simd_quatd, translation: SIMD3<Double>)] = [:]
        loop: for try await event in session.outputs {
            switch event {
            case .requestProgress(_, let fraction):
                progress(.reconstructing, fraction * 0.3)
            case .requestComplete(_, .poses(let result)):
                poses = result.posesBySample.mapValues {
                    (simd_quatd(vector: SIMD4<Double>($0.rotation.vector)), SIMD3<Double>($0.translation))
                }
            case .requestError(_, let error):
                stationLog.warning("Posen nicht berechnet: \(String(describing: error), privacy: .public)")
                return nil
            case .processingComplete, .processingCancelled:
                break loop
            default:
                continue
            }
        }
        let decoder = JSONDecoder()
        var arkit: [Int: SIMD3<Double>] = [:]
        for id in poses.keys {
            let url = input.appendingPathComponent(CaptureLayout.metaPath(id))
            guard let data = try? Data(contentsOf: url) else { continue }
            do {
                if let p = RoomAlignment.cameraPosition(try decoder.decode(FrameMeta.self, from: data)) { arkit[id] = p }
            } catch {
                stationLog.warning("Pose \(id) unlesbar: \(error.localizedDescription, privacy: .public)")
            }
        }
        var floorY: Double?
        if let data = try? Data(contentsOf: input.appendingPathComponent(CaptureLayout.roomInfoPath)) {
            floorY = try decoder.decode(RoomInfo.self, from: data).floorY
        }
        guard let result = RoomAlignment.alignment(poses: poses, arkit: arkit, floorY: floorY) else { return nil }
        stationLog.notice("Raumausrichtung: \(result.inliers) von \(arkit.count) Posenpaaren passend, Boden \(floorY.map { String($0) } ?? "geschätzt", privacy: .public), Maßstab \(result.transform.scale), Restfehler \(result.residual)")
        return result
    }

    /// Boden im Vorschaumodell suchen (`base` schon angewandt). `nil`, wenn keiner erkennbar ist —
    /// dann bleibt es bei `base`, ein Fehlschlag hier darf den Scan nicht kosten.
    static func floorLeveling(session: PhotogrammetrySession, base: Similarity, output: URL,
                              progress: @escaping ProgressHandler) async throws -> FloorLeveling.Result? {
        let preview = output.appendingPathComponent(".leveling.usdz")
        defer {
            do {
                if FileManager.default.fileExists(atPath: preview.path) { try FileManager.default.removeItem(at: preview) }
            } catch {
                stationLog.warning("Vorschaumodell nicht gelöscht: \(error.localizedDescription, privacy: .public)")
            }
        }
        // Immer mit Box rechnen, auch ohne `base`: Nur dann liegt die Vorschau im selben
        // Koordinatensystem wie der spätere Modelllauf, ohne Box zentriert Apple sie um.
        let geometry = photogrammetryGeometry(ModelAdjustment.Geometry(transform: base))
        try session.process(requests: [.modelFile(url: preview, detail: .preview, geometry: geometry)])
        loop: for try await event in session.outputs {
            switch event {
            case .requestProgress(_, let fraction):
                progress(.reconstructing, 0.3 + fraction * 0.2)
            case .requestError(_, let error):
                stationLog.warning("Vorschaumodell für den Boden fehlgeschlagen: \(String(describing: error), privacy: .public)")
                return nil
            case .processingComplete, .processingCancelled:
                break loop
            default:
                continue
            }
        }
        guard FileManager.default.fileExists(atPath: preview.path) else { return nil }
        let mesh = ModelExporter.triangleMesh(of: MDLAsset(url: preview))
        guard let result = FloorLeveling.level(mesh) else {
            stationLog.notice("Kein Boden im Vorschaumodell gefunden (\(mesh.triangles.count) Dreiecke)")
            return nil
        }
        stationLog.notice("Boden: \(result.floorArea) m², Neigung \(result.tiltDegrees)°")
        return result
    }

    /// Übersetzt den reinen Plan in Apples Typen. Reihenfolge der Photogrammetrie:
    /// skalieren, drehen, verschieben — genau wie `ModelAdjustment.geometry` rechnet.
    /// Halbe Kantenlänge der Box „nicht zuschneiden“ in Metern — größer als jeder Raum.
    static let uncroppedExtent: Float = 1000

    static func photogrammetryGeometry(_ g: ModelAdjustment.Geometry) -> PhotogrammetrySession.Request.Geometry {
        let q = g.transform.rotation.vector
        let transform = Transform(scale: SIMD3(repeating: Float(g.transform.scale)),
                                  rotation: simd_quatf(vector: SIMD4<Float>(q)),
                                  translation: SIMD3<Float>(g.transform.translation))
        // Ohne Box ignoriert die Photogrammetrie die Transformation stillschweigend und stellt das
        // Modell nur mittig auf y = 0 (gemessen: 90° um x ergab ohne Box unveränderte
        // Maße, mit Box gedrehte). Deshalb ohne Zuschnitt eine Box, die nichts abschneidet.
        let lo = g.cropMin.map(SIMD3<Float>.init) ?? SIMD3(repeating: -Self.uncroppedExtent)
        let hi = g.cropMax.map(SIMD3<Float>.init) ?? SIMD3(repeating: Self.uncroppedExtent)
        return PhotogrammetrySession.Request.Geometry(bounds: BoundingBox(min: lo, max: hi), transform: transform)
    }

    // MARK: - Konfiguration

    static func configuration(for plan: ReconstructionPlan, checkpoint: URL) -> PhotogrammetrySession.Configuration {
        var config = PhotogrammetrySession.Configuration()
        config.featureSensitivity = plan.highFeatureSensitivity ? .high : .normal
        config.sampleOrdering = plan.sequentialImages ? .sequential : .unordered
        config.isObjectMaskingEnabled = plan.objectMasking
        config.ignoreBoundingBox = plan.ignoreBoundingBox
        config.checkpointDirectory = checkpoint
        if plan.quadMesh { config.meshPrimitive = .quad }
        if plan.detail == .custom {
            var spec = PhotogrammetrySession.Configuration.CustomDetailSpecification()
            if let polys = plan.maxPolygons { spec.maximumPolygonCount = UInt(polys) }
            spec.maximumTextureDimension = textureDimension(plan.textureSize ?? 8192)
            spec.outputTextureMaps = textureMaps(plan.textureMaps)
            spec.textureFormat = .png
            config.customDetailSpecification = spec
        }
        return config
    }

    static func detail(_ d: DetailLevel) -> PhotogrammetrySession.Request.Detail {
        switch d {
        case .preview: .preview
        case .reduced: .reduced
        case .medium: .medium
        case .full: .full
        case .raw: .raw
        case .custom: .custom
        }
    }

    static func textureDimension(_ size: Int) -> PhotogrammetrySession.Configuration.CustomDetailSpecification.TextureDimension {
        switch size {
        case ..<1500: .oneK
        case ..<3000: .twoK
        case ..<6000: .fourK
        case ..<12000: .eightK
        default: .sixteenK
        }
    }

    static func textureMaps(_ maps: TextureMaps) -> PhotogrammetrySession.Configuration.CustomDetailSpecification.TextureMapOutputs {
        var out: PhotogrammetrySession.Configuration.CustomDetailSpecification.TextureMapOutputs = []
        if maps.contains(.diffuse) { out.insert(.diffuseColor) }
        if maps.contains(.normal) { out.insert(.normal) }
        if maps.contains(.roughness) { out.insert(.roughness) }
        if maps.contains(.ambientOcclusion) { out.insert(.ambientOcclusion) }
        if maps.contains(.displacement) { out.insert(.displacement) }
        return out
    }

    // MARK: - Bildauswahl

    struct Selection { var kept: [Int]; var discarded: Int }

    /// Objekt: unscharfe HEICs wandern nach `discarded/`, weil die Session den Ordner liest.
    /// Raum und Drehteller: unscharfe Bildnummern werden nur ausgelassen (Tiefe und
    /// Metadaten hängen an der Nummer).
    func filterImages(input: URL, kind: ScanKind) throws -> Selection {
        let imagesDir = input.appendingPathComponent(CaptureLayout.images)
        let names = try FileManager.default.contentsOfDirectory(atPath: imagesDir.path)
            .filter { $0.lowercased().hasSuffix(".heic") || $0.lowercased().hasSuffix(".jpg") }
            .sorted()
        guard !names.isEmpty else { throw ReconstructionError.noImages }
        let scores = names.map { SharpnessFilter.sharpness(of: imagesDir.appendingPathComponent($0)) ?? 0 }
        let decision = SharpnessFilter.select(scores: scores)

        if kind.hasFrameFiles {
            let indices = names.compactMap { Int($0.split(separator: ".").first ?? "") }
            return Selection(kept: decision.keep.compactMap { indices.indices.contains($0) ? indices[$0] : nil },
                             discarded: decision.discard.count)
        }
        let discardedDir = input.appendingPathComponent("discarded")
        try FileManager.default.createDirectory(at: discardedDir, withIntermediateDirectories: true)
        for i in decision.discard {
            try FileManager.default.moveItem(at: imagesDir.appendingPathComponent(names[i]),
                                             to: discardedDir.appendingPathComponent(names[i]))
        }
        return Selection(kept: decision.keep, discarded: decision.discard.count)
    }
}

/// Baut aus den drei Dateien eines Raum- oder Drehtellerbildes ein `PhotogrammetrySample`.
enum FrameSampleLoader {
    static let ciContext = CIContext()

    static func sample(index: Int, root: URL) -> PhotogrammetrySample? {
        let imageURL = root.appendingPathComponent(CaptureLayout.imagePath(index))
        guard let ci = CIImage(contentsOf: imageURL, options: [.applyOrientationProperty: false]),
              let buffer = pixelBuffer(from: ci) else {
            stationLog.warning("Bild \(index) nicht lesbar")
            return nil
        }
        var sample = PhotogrammetrySample(id: index, image: buffer)

        if let data = try? Data(contentsOf: root.appendingPathComponent(CaptureLayout.depthPath(index))) {
            do { sample.depthDataMap = try depthBuffer(DepthMap.decode(data)) } catch {
                stationLog.warning("Tiefe zu Bild \(index) unlesbar: \(String(describing: error), privacy: .public)")
            }
        }
        if let data = try? Data(contentsOf: root.appendingPathComponent(CaptureLayout.metaPath(index))) {
            do {
                let meta = try JSONDecoder().decode(FrameMeta.self, from: data)
                if let g = meta.deviceGravity {
                    sample.gravity = CMAcceleration(x: g.x, y: g.y, z: g.z)
                }
            } catch {
                stationLog.warning("Metadaten zu Bild \(index) unlesbar: \(String(describing: error), privacy: .public)")
            }
        }
        return sample
    }

    static func pixelBuffer(from image: CIImage) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        CVPixelBufferCreate(kCFAllocatorDefault, Int(image.extent.width), Int(image.extent.height),
                            kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
        guard let buffer else { return nil }
        ciContext.render(image, to: buffer)
        return buffer
    }

    static func depthBuffer(_ depth: DepthMap) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, depth.width, depth.height,
                            kCVPixelFormatType_DepthFloat32, nil, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        depth.meters.withUnsafeBufferPointer { src in
            for y in 0..<depth.height {
                let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float32.self)
                for x in 0..<depth.width { row[x] = src[y * depth.width + x] }
            }
        }
        return buffer
    }
}

/// Wandelt das USDZ in weitere Formate und misst es aus.
public enum ModelExporter {
    /// Liefert die erzeugten Dateinamen (relativ zu `dir`). Nicht exportierbare Formate
    /// werden mit Warnung übersprungen statt den ganzen Auftrag scheitern zu lassen.
    public static func export(usdz: URL, formats: [ExportFormat], to dir: URL) throws -> [String] {
        let wanted = formats.filter { $0 != .usdz }
        guard !wanted.isEmpty else { return [] }
        let asset = MDLAsset(url: usdz)
        asset.loadTextures()
        var written: [String] = []
        for format in wanted {
            let ext = format.rawValue
            guard MDLAsset.canExportFileExtension(ext) else {
                stationLog.warning("ModelIO kann .\(ext, privacy: .public) nicht schreiben")
                continue
            }
            let name = "\(PhotogrammetryReconstructor.modelName).\(ext)"
            let url = dir.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: url)
            try asset.export(to: url)
            written.append(name)
            // OBJ schreibt eine .mtl plus Texturbilder daneben — alles mitliefern,
            // sonst kommt auf dem iPhone ein Modell ohne Farbe an.
            let mtl = "\(PhotogrammetryReconstructor.modelName).mtl"
            let mtlURL = dir.appendingPathComponent(mtl)
            if format == .obj, let text = try? String(contentsOf: mtlURL, encoding: .utf8) {
                written.append(mtl)
                for texture in textureFiles(inMTL: text)
                where FileManager.default.fileExists(atPath: dir.appendingPathComponent(texture).path)
                    && !written.contains(texture) {
                    written.append(texture)
                }
            }
        }
        return written
    }

    /// Texturdateien aus `map_…`-Zeilen einer MTL-Datei. Nur sichere, relative Namen —
    /// die Liste geht als Dateiname über das Netz.
    static func textureFiles(inMTL text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[0].hasPrefix("map_") else { return nil }
            let name = String(parts[1]).trimmingCharacters(in: .whitespaces)
            return (try? PathSafety.validate(name, maxDepth: 1)) != nil ? name : nil
        }
    }

    /// Misst, was die Photogrammetrie tatsächlich geliefert hat. Die Detailvorgaben sind
    /// Obergrenzen — wie viel davon ankommt, hängt von Bildzahl und Bildauflösung ab
    /// (Härtetest: 3-MP-Bilder → 2K-Textur, 12-MP-Bilder → 4K, bei 8K-Vorgabe).
    public static func measure(_ url: URL) -> (textureSize: Int?, triangles: Int) {
        let asset = MDLAsset(url: url)
        asset.loadTextures()
        var triangles = 0
        var texture: Int?
        let meshes = asset.childObjects(of: MDLMesh.self).compactMap { $0 as? MDLMesh }
        for mesh in meshes {
            for case let sub as MDLSubmesh in mesh.submeshes ?? [] {
                if sub.geometryType == .triangles { triangles += sub.indexCount / 3 }
                if sub.geometryType == .quads { triangles += sub.indexCount / 4 * 2 }
                let property = sub.material?.property(with: .baseColor)
                if let dims = property?.textureSamplerValue?.texture?.dimensions {
                    texture = max(texture ?? 0, Int(max(dims.x, dims.y)))
                }
            }
        }
        return (texture, triangles)
    }

    /// STL für den 3D-Drucker: in **Millimetern** (STL kennt keine Einheit, Slicer wie Bambu
    /// Studio lesen mm — ModelIO schriebe Meter, das Modell käme 1000-fach zu klein an),
    /// geschweißt, Löcher geschlossen und bei Objekten mit planer Unterseite.
    public static func writePrintableSTL(usdz: URL, flatBottom: Bool, to url: URL) throws -> PrintAnalysis {
        var mesh = triangleMesh(of: MDLAsset(url: usdz))
        guard !mesh.triangles.isEmpty else { throw ReconstructionError.failed(L("Modell enthält keine Dreiecke")) }
        let minY = mesh.positions.map(\.y).min() ?? 0
        // 0,5 mm über dem tiefsten Punkt abschneiden: ergibt eine saubere Standfläche.
        mesh = mesh.printReady(cutHeight: flatBottom ? minY + 0.0005 : nil)
        try mesh.stlBinary(scale: 1000).write(to: url, options: .atomic)
        return mesh.analysis()
    }

    /// Alle Dreiecke des Modells in Weltkoordinaten (Meter).
    static func triangleMesh(of asset: MDLAsset) -> TriangleMesh {
        var result = TriangleMesh()
        for case let mesh as MDLMesh in asset.childObjects(of: MDLMesh.self) {
            guard let attribute = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3)
            else { continue }
            let world = MDLTransform.globalTransform(with: mesh, atTime: 0)
            let base = UInt32(result.positions.count)
            let bytes = attribute.map.bytes
            for i in 0..<mesh.vertexCount {
                let p = bytes.advanced(by: i * attribute.stride).assumingMemoryBound(to: Float.self)
                let v = world * SIMD4<Float>(p[0], p[1], p[2], 1)
                result.positions.append(SIMD3(v.x, v.y, v.z))
            }
            for case let sub as MDLSubmesh in mesh.submeshes ?? [] where sub.geometryType == .triangles {
                // Die Map muss leben, solange auf ihre Bytes zugegriffen wird.
                let map = sub.indexBuffer(asIndexType: .uInt32).map()
                let indices = map.bytes.bindMemory(to: UInt32.self, capacity: sub.indexCount)
                for t in stride(from: 0, to: sub.indexCount - 2, by: 3) {
                    result.triangles.append(SIMD3(base + indices[t], base + indices[t + 1], base + indices[t + 2]))
                }
                withExtendedLifetime(map) {}
            }
        }
        return result
    }

    public static func dimensions(of url: URL) -> Dimensions? {
        let box = MDLAsset(url: url).boundingBox
        let size = box.maxBounds - box.minBounds
        guard size.x.isFinite, size.x > 0 else { return nil }
        return Dimensions(width: Double(size.x), height: Double(size.y), depth: Double(size.z))
    }
}
