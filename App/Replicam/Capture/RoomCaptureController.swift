// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import ARKit
import CoreImage
import ModelIO
import MetalKit
import Observation
import RealityKit
import ReplicamCore

/// Raumaufnahme: ARKit mit LiDAR. Speichert automatisch hochaufgelöste Einzelbilder samt
/// Tiefe und Schwerkraft, sobald sich die Kamera genug bewegt hat, und hält parallel das
/// LiDAR-Netz als Sofortvorschau.
@MainActor
@Observable
final class RoomCaptureController: NSObject {
    enum State: Equatable { case idle, running, saving, done, failed(String) }

    private(set) var state: State = .idle
    private(set) var framesSaved = 0
    private(set) var skippedBlurry = 0
    /// Aktueller Hinweis an den Nutzer, `nil` = alles gut.
    private(set) var guidance: String?
    private(set) var trackingOK = false

    let arView: ARView
    private let captureFolder: URL
    private var selector = KeyframeSelector()
    private var coach = RoomMotionCoach()
    private var settle = TrackingSettle()
    /// Letzte ausgewertete Pose — daraus Tempo und vorhergesagte Unschärfe.
    private var lastMotionSample: MotionBlur.Sample?
    private var blurWarning = false
    static let blurMessage = L("Langsamer bewegen — bei diesem Licht verwischen die Bilder.")
    private var tuning: CaptureTuning
    private var isCapturingHighRes = false
    private var lastEvaluation = Date.distantPast
    private let ciContext = CIContext()

    /// Gemessen: Mit 24 Bildern über 3 m Weg lieferte die Photogrammetrie je Lauf
    /// einen anderen „Raum“ (22 cm bis 1,2 m statt 6,7 m) — darunter lohnt das Rechnen nicht.
    static let minimumImages = 60
    /// Richtwert für einen Wohnraum.
    static let targetImages = 150

    static var isSupported: Bool {
        ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
            && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    }

    init(captureFolder: URL, tuning: CaptureTuning) {
        self.captureFolder = captureFolder
        self.tuning = tuning
        self.arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        super.init()
        arView.session.delegate = self
        // Erfasste Flächen als Netz einblenden: zeigt sofort, was schon abgedeckt ist.
        arView.debugOptions.insert(.showSceneUnderstanding)
        arView.environment.sceneUnderstanding.options = []
    }

    func start() {
        for sub in [CaptureLayout.images, CaptureLayout.depth, CaptureLayout.meta] {
            try? FileManager.default.createDirectory(at: captureFolder.appendingPathComponent(sub),
                                                     withIntermediateDirectories: true)
        }
        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .mesh
        config.frameSemantics = [.sceneDepth, .smoothedSceneDepth]
        config.environmentTexturing = .none
        // Böden erkennen: Ihre Höhe legt den Raum auf dem Mac auf y = 0.
        config.planeDetection = [.horizontal]
        // Videoformat, das Apple für hochaufgelöste Einzelbilder empfiehlt.
        if let format = ARWorldTrackingConfiguration.recommendedVideoFormatForHighResolutionFrameCapturing {
            config.videoFormat = format
        }
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        state = .running
        Task { await lockCamera() }
    }

    /// Belichtung, Weißabgleich und Fokus nach dem Einmessen fixieren: gleichmäßige Textur
    /// über alle Bilder. Brennweite: ARKit nutzt die Weitwinkelkamera mit fester Brennweite —
    /// das ist für Photogrammetrie richtig (konstante Optik über die ganze Serie).
    private func lockCamera() async {
        guard tuning.lockExposureAndWhiteBalance,
              let device = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else { return }
        try? await Task.sleep(for: .seconds(1.5)) // Automatik erst einmessen lassen
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isExposureModeSupported(.locked) {
                device.setExposureTargetBias(tuning.exposureBias, completionHandler: nil)
                device.exposureMode = .locked
            }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
        } catch {
            appLog.warning("Kamera nicht fixierbar: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Beendet die Aufnahme und speichert das LiDAR-Netz als Sofortvorschau.
    func finish() async -> URL? {
        state = .saving
        let allAnchors = arView.session.currentFrame?.anchors ?? []
        let anchors = allAnchors.compactMap { $0 as? ARMeshAnchor }
        arView.session.pause()
        writeRoomInfo(floorY: Self.floorHeight(allAnchors.compactMap { $0 as? ARPlaneAnchor }))
        let preview = captureFolder.deletingLastPathComponent().appendingPathComponent(ScanLibrary.previewFileName)
        do {
            try MeshPreviewExporter.export(anchors, to: preview)
            state = .done
            return preview
        } catch {
            appLog.warning("Vorschau nicht gespeichert: \(error.localizedDescription, privacy: .public)")
            state = .done
            return nil
        }
    }

    /// Höhe der größten als Boden erkannten Fläche — die kleinen sind oft Teppiche oder Stufen.
    static func floorHeight(_ planes: [ARPlaneAnchor]) -> Double? {
        planes.filter { $0.classification == .floor }
            .max { $0.planeExtent.width * $0.planeExtent.height < $1.planeExtent.width * $1.planeExtent.height }
            .map { Double($0.transform.columns.3.y) }
    }

    private func writeRoomInfo(floorY: Double?) {
        let url = captureFolder.appendingPathComponent(CaptureLayout.roomInfoPath)
        do {
            try JSONEncoder().encode(RoomInfo(floorY: floorY)).write(to: url, options: .atomic)
        } catch {
            appLog.warning("Raumangaben nicht gespeichert: \(error.localizedDescription, privacy: .public)")
        }
    }

    func cancel() {
        arView.session.pause()
        state = .idle
    }

    // MARK: - Bildauswahl

    fileprivate func handle(frame: ARFrame) {
        guard state == .running else { return }
        let sample = MotionBlur.Sample(timestamp: frame.timestamp, transform: frame.camera.transform)
        let trackingNormal: Bool
        if case .normal = frame.camera.trackingState { trackingNormal = true } else { trackingNormal = false }
        // Jedes Bild zählt fürs Einschwingen, nicht nur die ausgewerteten.
        let settled = settle.observe(sample, trackingNormal: trackingNormal)
        trackingOK = trackingNormal
        guard trackingNormal else {
            guidance = Self.message(for: frame.camera.trackingState)
            lastMotionSample = nil
            return
        }
        // Höchstens 10 Bewertungen pro Sekunde — das Bild reicht zur Entscheidung.
        let now = Date()
        guard now.timeIntervalSince(lastEvaluation) > 0.1 else { return }
        lastEvaluation = now

        let blur = lastMotionSample.flatMap {
            MotionBlur.predictedPixels(from: $0, to: sample, exposure: frame.camera.exposureDuration,
                                       focalLengthPx: frame.camera.intrinsics[0][0])
        }
        lastMotionSample = sample
        blurWarning = MotionBlur.isWarning(blur, wasWarning: blurWarning)

        let pose = Self.pose(from: frame.camera.transform)
        // Der Coach sieht jede Bewertung, auch während ein Foto entsteht — sonst misst er Tempo falsch.
        let advice = coach.observe(pose, at: frame.timestamp)
        guidance = advice?.message ?? (blurWarning ? Self.blurMessage : nil)
        // Kurz nach Trackingbeginn kann die Pose noch falsch sein — solche Bilder verderben die Ausrichtung.
        guard settled, !isCapturingHighRes else { return }
        // Erst die billige Posenprüfung, nur dann Schärfe rechnen.
        guard selector.evaluate(pose: pose, sharpness: .greatestFiniteMagnitude) == .keep else {
            if selector.kept.count >= selector.policy.maxFrames {
                guidance = L("Bildlimit erreicht — Aufnahme beenden.")
            }
            return
        }
        if MotionBlur.rejects(blur) {
            skippedBlurry += 1
            guidance = Self.blurMessage
            return
        }
        guard let luma = FrameAnalysis.luma(from: frame.capturedImage) else { return }
        let sharpness = ImageQuality.analyze(luma).sharpness
        switch selector.offer(pose: pose, sharpness: sharpness) {
        case .keep:
            captureHighResolution(index: selector.kept.count - 1, depthFrame: frame)
        case .skipBlurry:
            skippedBlurry += 1
            guidance = L("Langsamer bewegen — Bilder verwackeln.")
        case .skipRedundant, .skipLimitReached:
            break
        }
    }

    /// Pose, Schwerkraft, Tiefe und Zeitstempel kommen immer aus **demselben** `ARFrame` wie die
    /// Pixel. Früher stammten sie vom Videobild der Entscheidung, das Foto aber kam später
    /// (laut `RoomMotionCoach` rund 0,5 s) — Bild und Pose passten nicht zusammen, der Splat aus
    /// dem Raumscan vom 03.12. bestand aus Schlieren. ARKit füllt im hochaufgelösten Bild Pose und
    /// Frame-Semantik selbst aus (Doku zu `captureHighResolutionFrame`, SDK 27.2).
    private func captureHighResolution(index: Int, depthFrame: ARFrame) {
        isCapturingHighRes = true
        // Ersatz für den Fehlerfall sofort sichern: ARKit verwendet die Puffer des Videobilds wieder.
        let fallback = CapturedFrame(depthFrame)
        arView.session.captureHighResolutionFrame { [weak self] hiRes, error in
            // Innerhalb des Rückrufs kopieren — der Rahmen gilt nur hier sicher.
            let captured = hiRes.map(CapturedFrame.init)
            Task { @MainActor in
                guard let self else { return }
                defer { self.isCapturingHighRes = false }
                if let error { appLog.info("Hochauflösendes Bild nicht verfügbar, nutze Videobild: \(error.localizedDescription, privacy: .public)") }
                if let captured, captured.depth == nil {
                    appLog.warning("Hochauflösendes Bild \(index) ohne LiDAR-Tiefe — wird ohne Tiefe gespeichert")
                }
                do {
                    try self.write(index: index, frame: captured ?? fallback)
                    self.framesSaved += 1
                } catch {
                    appLog.error("Bild \(index) nicht gespeichert: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// Alles, was zu einem gespeicherten Bild gehört, aus genau einem `ARFrame`.
    struct CapturedFrame: @unchecked Sendable {
        let image: CVPixelBuffer
        let intrinsics: simd_float3x3
        let transform: simd_float4x4
        let gravity: SIMD3<Double>
        let depth: DepthMap?
        let timestamp: TimeInterval

        init(_ frame: ARFrame) {
            image = frame.capturedImage
            intrinsics = frame.camera.intrinsics
            transform = frame.camera.transform
            gravity = RoomCaptureController.gravityInCamera(frame.camera.transform)
            depth = (frame.smoothedSceneDepth?.depthMap ?? frame.sceneDepth?.depthMap).flatMap(FrameAnalysis.depthMap)
            timestamp = frame.timestamp
        }
    }

    private func write(index: Int, frame: CapturedFrame) throws {
        let (image, intrinsics, depth, gravity, transform, timestamp) =
            (frame.image, frame.intrinsics, frame.depth, frame.gravity, frame.transform, frame.timestamp)
        let ci = CIImage(cvPixelBuffer: image)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let heic = ciContext.heifRepresentation(of: ci, format: .RGBA8, colorSpace: space,
                                                      options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92])
        else { throw CocoaError(.fileWriteUnknown) }
        try heic.write(to: captureFolder.appendingPathComponent(CaptureLayout.imagePath(index)))

        if let depth {
            try depth.encoded().write(to: captureFolder.appendingPathComponent(CaptureLayout.depthPath(index)))
        }
        let meta = FrameMeta(
            gravity: [gravity.x, gravity.y, gravity.z],
            transform: (0..<4).flatMap { c in (0..<4).map { r in transform[c][r] } },
            intrinsics: [intrinsics[0][0], intrinsics[1][1], intrinsics[2][0], intrinsics[2][1]],
            imageWidth: CVPixelBufferGetWidth(image), imageHeight: CVPixelBufferGetHeight(image),
            timestamp: timestamp)
        try JSONEncoder().encode(meta).write(to: captureFolder.appendingPathComponent(CaptureLayout.metaPath(index)))
    }

    // MARK: - Hilfen

    nonisolated static func pose(from t: simd_float4x4) -> CameraPose {
        // ARKit-Kamera blickt entlang −Z.
        CameraPose(position: [t.columns.3.x, t.columns.3.y, t.columns.3.z],
                   forward: -SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z))
    }

    /// Schwerkraft (Welt −Y, in g) ins Kamerasystem gedreht.
    nonisolated static func gravityInCamera(_ t: simd_float4x4) -> SIMD3<Double> {
        let r = simd_float3x3(SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z),
                              SIMD3(t.columns.1.x, t.columns.1.y, t.columns.1.z),
                              SIMD3(t.columns.2.x, t.columns.2.y, t.columns.2.z))
        let g = r.transpose * SIMD3<Float>(0, -1, 0)
        return SIMD3(Double(g.x), Double(g.y), Double(g.z))
    }

    static func message(for state: ARCamera.TrackingState) -> String? {
        switch state {
        case .normal: nil
        case .notAvailable: L("Kamera nicht verfügbar.")
        case .limited(.excessiveMotion): L("Langsamer bewegen.")
        case .limited(.insufficientFeatures): L("Zu wenig Struktur — mehr Raum ins Bild nehmen oder Licht an.")
        case .limited(.initializing): L("Wird eingemessen — iPhone langsam schwenken.")
        case .limited(.relocalizing): L("Orientierung wird wiedergefunden — zurück zur letzten Stelle.")
        case .limited: L("Tracking eingeschränkt.")
        }
    }
}

extension RoomCaptureController: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // ARFrame nicht über Aufrufe hinweg halten — ARKit recycelt die Puffer.
        let f = frame
        MainActor.assumeIsolated { handle(frame: f) }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let text = error.localizedDescription
        Task { @MainActor in self.state = .failed(text) }
    }
}

/// Schreibt die LiDAR-Netze als USDZ — die grobe, aber sofortige Raumvorschau.
enum MeshPreviewExporter {
    static func export(_ anchors: [ARMeshAnchor], to url: URL) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        let allocator = MTKMeshBufferAllocator(device: device)
        let asset = MDLAsset(bufferAllocator: allocator)
        for anchor in anchors {
            let g = anchor.geometry
            var positions: [SIMD3<Float>] = []
            positions.reserveCapacity(g.vertices.count)
            let vb = g.vertices.buffer.contents()
            for i in 0..<g.vertices.count {
                let p = vb.advanced(by: g.vertices.offset + g.vertices.stride * i).assumingMemoryBound(to: SIMD3<Float>.self).pointee
                let world = anchor.transform * SIMD4(p, 1)
                positions.append([world.x, world.y, world.z])
            }
            let indexCount = g.faces.count * g.faces.indexCountPerPrimitive
            let indexData = Data(bytes: g.faces.buffer.contents(), count: indexCount * g.faces.bytesPerIndex)
            let vertexData = positions.withUnsafeBufferPointer { Data(buffer: $0) }
            let vertexBuffer = allocator.newBuffer(with: vertexData, type: .vertex)
            let indexBuffer = allocator.newBuffer(with: indexData, type: .index)
            let submesh = MDLSubmesh(indexBuffer: indexBuffer, indexCount: indexCount,
                                     indexType: g.faces.bytesPerIndex == 4 ? .uInt32 : .uInt16,
                                     geometryType: .triangles, material: nil)
            let descriptor = MDLVertexDescriptor()
            descriptor.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
            descriptor.layouts[0] = MDLVertexBufferLayout(stride: MemoryLayout<SIMD3<Float>>.stride)
            let mesh = MDLMesh(vertexBuffer: vertexBuffer, vertexCount: positions.count,
                               descriptor: descriptor, submeshes: [submesh])
            mesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.5)
            asset.add(mesh)
        }
        try? FileManager.default.removeItem(at: url)
        try asset.export(to: url)
    }
}
