// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import AVFoundation
import Observation
import ReplicamCore

/// Kamera für den Drehteller: LiDAR-Tiefenkamera, größte Fotoauflösung mit Tiefe,
/// Schärfe, Belichtung und Weißabgleich nach dem Einmessen fixiert.
///
/// `@unchecked Sendable`: Alle AVFoundation-Objekte werden ausschließlich auf `queue` angefasst.
final class TurntableCamera: NSObject, @unchecked Sendable {
    struct Photo: Sendable {
        var heic: Data
        var depth: DepthMap?
        var width: Int
        var height: Int
        /// fx, fy, cx, cy in Pixeln des Fotos — leer, wenn das Gerät keine Kalibrierung liefert.
        var intrinsics: [Float]
    }

    enum CameraError: LocalizedError {
        case noLiDAR, noDepthFormat, configuration(String), noPhotoData

        var errorDescription: String? {
            switch self {
            case .noLiDAR: L("Keine LiDAR-Kamera gefunden.")
            case .noDepthFormat: L("Die Kamera liefert keine Tiefe zu Fotos.")
            case .configuration(let s): L("Kamera ließ sich nicht einrichten: \(s)")
            case .noPhotoData: L("Foto ohne Bilddaten.")
            }
        }
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "\(ProductInfo.identifier).turntable")
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var device: AVCaptureDevice?
    private var onFrame: (@Sendable (LumaImage) -> Void)?
    private var pending: [Int64: CheckedContinuation<Photo, Error>] = [:]

    static var isSupported: Bool {
        AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) != nil
    }

    /// Richtet die Kamera ein und startet sie. Liefert eine Beschreibung wie „5712 × 4284 · LiDAR-Tiefe“.
    func start(onFrame: @escaping @Sendable (LumaImage) -> Void) async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            queue.async { [self] in
                do {
                    self.onFrame = onFrame
                    let info = try configure()
                    session.startRunning()
                    cont.resume(returning: info)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func stop() {
        queue.async { [self] in session.stopRunning() }
    }

    private func configure() throws -> String {
        guard let device = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) else {
            throw CameraError.noLiDAR
        }
        self.device = device
        // Größte Fotoauflösung unter den Formaten, die Tiefe zu Fotos liefern.
        func area(_ d: CMVideoDimensions) -> Int { Int(d.width) * Int(d.height) }
        let candidates = device.formats.filter { !$0.supportedDepthDataFormats.isEmpty }
        guard let format = candidates.max(by: {
            area($0.supportedMaxPhotoDimensions.max(by: { area($0) < area($1) }) ?? .init()) <
                area($1.supportedMaxPhotoDimensions.max(by: { area($0) < area($1) }) ?? .init())
        }), let maxDims = format.supportedMaxPhotoDimensions.max(by: { area($0) < area($1) }) else {
            throw CameraError.noDepthFormat
        }
        let depthFormat = format.supportedDepthDataFormats
            .filter { CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat32 }
            .max { area($0.formatDescription.dimensions) < area($1.formatDescription.dimensions) }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw CameraError.configuration(L("Eingang")) }
            session.addInput(input)
        }
        guard session.canAddOutput(photoOutput), session.canAddOutput(videoOutput) else {
            throw CameraError.configuration(L("Ausgänge"))
        }
        session.addOutput(photoOutput)
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(videoOutput)

        try device.lockForConfiguration()
        device.activeFormat = format
        if let depthFormat { device.activeDepthDataFormat = depthFormat }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        device.unlockForConfiguration()

        photoOutput.maxPhotoDimensions = maxDims
        photoOutput.maxPhotoQualityPrioritization = .quality
        photoOutput.isDepthDataDeliveryEnabled = photoOutput.isDepthDataDeliverySupported
        let depthText = photoOutput.isDepthDataDeliveryEnabled ? L("LiDAR-Tiefe") : L("ohne Tiefe")
        return "\(maxDims.width) × \(maxDims.height) · \(depthText)"
    }

    /// Fixiert Schärfe, Belichtung und Weißabgleich: Alle Bilder sehen gleich aus, und
    /// Helligkeitsschwankungen gelten im Auslöser nicht als Bewegung.
    func lock(exposureBias: Float) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                defer { cont.resume() }
                guard let device else { return }
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }
                    if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                    if device.isExposureModeSupported(.locked) {
                        device.setExposureTargetBias(exposureBias, completionHandler: nil)
                        device.exposureMode = .locked
                    }
                    if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
                } catch {
                    appLog.warning("Kamera nicht fixierbar: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    func capture() async throws -> Photo {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Photo, Error>) in
            queue.async { [self] in
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
                settings.photoQualityPrioritization = .quality
                settings.flashMode = .off
                settings.isDepthDataDeliveryEnabled = photoOutput.isDepthDataDeliveryEnabled
                settings.embedsDepthDataInPhoto = false // Tiefe liegt als eigene Datei daneben
                if photoOutput.isCameraCalibrationDataDeliverySupported {
                    settings.isCameraCalibrationDataDeliveryEnabled = true
                }
                pending[settings.uniqueID] = cont
                photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    static func intrinsics(of calibration: AVCameraCalibrationData?, width: Int, height: Int) -> [Float] {
        guard let calibration else { return [] }
        let m = calibration.intrinsicMatrix
        let scale = Float(width) / Float(calibration.intrinsicMatrixReferenceDimensions.width)
        return [m[0][0] * scale, m[1][1] * scale, m[2][0] * scale, m[2][1] * scale]
    }
}

extension TurntableCamera: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = sampleBuffer.imageBuffer,
              let luma = FrameAnalysis.luma(from: buffer, maxSide: 96) else { return }
        onFrame?(luma)
    }
}

extension TurntableCamera: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        // Fotos kommen auf einer eigenen Warteschlange von AVFoundation an — erst auswerten,
        // dann für `pending` auf `queue` wechseln.
        let id = photo.resolvedSettings.uniqueID
        let result: Result<Photo, Error>
        if let error {
            result = .failure(error)
        } else if let heic = photo.fileDataRepresentation() {
            let dims = photo.resolvedSettings.photoDimensions
            let depth = photo.depthData
                .map { $0.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap }
                .flatMap(FrameAnalysis.depthMap)
            result = .success(Photo(heic: heic, depth: depth, width: Int(dims.width), height: Int(dims.height),
                                    intrinsics: Self.intrinsics(of: photo.cameraCalibrationData,
                                                                width: Int(dims.width), height: Int(dims.height))))
        } else {
            result = .failure(CameraError.noPhotoData)
        }
        queue.async { [self] in pending.removeValue(forKey: id)?.resume(with: result) }
    }
}

/// Ablauf am Drehteller: Runden, automatisches Auslösen, Hinweise, Speichern.
@MainActor
@Observable
final class TurntableCaptureModel {
    enum Phase: Equatable { case starting, measuring, ready, failed(String) }

    private(set) var phase: Phase = .starting
    private(set) var ring: TurntableRing = .middle
    private(set) var counts: [TurntableRing: Int] = [:]
    private(set) var status = L("Kamera startet …")
    private(set) var hint: String?
    private(set) var cameraInfo: String?
    private(set) var framesSaved = 0

    let camera = TurntableCamera()
    private let captureFolder: URL
    private let tuning: CaptureTuning
    private var trigger = TurntableTrigger()
    private var isCapturing = false
    private var hintTask: Task<Void, Never>?

    /// Unter dieser Zahl ist die Photogrammetrie unzuverlässig.
    static let minimumImages = 30
    var target: Int { trigger.policy.targetPerRing }
    var countInRing: Int { counts[ring, default: 0] }
    /// Pausiert: Es wird nicht ausgelöst, solange das iPhone umgestellt wird.
    var isPaused: Bool { trigger.isPaused }

    init(captureFolder: URL, tuning: CaptureTuning) {
        self.captureFolder = captureFolder
        self.tuning = tuning
    }

    func start() async {
        do {
            for sub in [CaptureLayout.images, CaptureLayout.depth, CaptureLayout.meta] {
                try FileManager.default.createDirectory(at: captureFolder.appendingPathComponent(sub),
                                                        withIntermediateDirectories: true)
            }
            cameraInfo = try await camera.start { [weak self] luma in
                Task { @MainActor in self?.handle(luma) }
            }
            phase = .measuring
            status = L("Schärfe und Licht werden eingemessen …")
            try? await Task.sleep(for: .seconds(1.5)) // Automatik einschwingen lassen
            await camera.lock(exposureBias: tuning.exposureBias)
            phase = .ready
            status = L("Bereit — Teller ein Stück drehen und loslassen.")
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func stop() {
        camera.stop()
        hintTask?.cancel()
    }

    /// Neue Runde beginnt pausiert: Das iPhone wird umgestellt, „Weiter“ startet die Aufnahme.
    func nextRing() {
        guard let next = TurntableRing(rawValue: ring.rawValue + 1) else { return }
        ring = next
        trigger.startRing()
        trigger.pause()
        status = L("Pause — iPhone umstellen, dann „Weiter“.")
    }

    func togglePause() {
        if trigger.isPaused {
            trigger.resume()
            status = L("Weiter — Teller drehen und loslassen.")
        } else {
            trigger.pause()
            status = L("Pause — es werden keine Bilder gemacht.")
        }
    }

    private func handle(_ luma: LumaImage) {
        guard phase == .ready, !isCapturing else { return }
        switch trigger.offer(luma) {
        case .paused: return
        case .moving: status = L("Dreht …")
        case .settling: status = L("Ruhig halten …")
        case .unchanged: status = countInRing >= target ? L("Runde voll — nächste Runde oder fertig.") : L("Weiterdrehen.")
        case .capture(let largeStep):
            if largeStep { show(hint: L("Kleiner drehen — etwa 10° pro Schritt, damit sich die Bilder überlappen.")) }
            Task { await capture() }
        }
    }

    private func capture() async {
        isCapturing = true
        defer { isCapturing = false }
        status = L("Foto …")
        do {
            let photo = try await camera.capture()
            try write(photo, index: framesSaved)
            framesSaved += 1
            counts[ring, default: 0] += 1
            status = L("\(countInRing) von \(target) — weiterdrehen.")
        } catch {
            appLog.error("Drehteller-Foto fehlgeschlagen: \(error.localizedDescription, privacy: .public)")
            show(hint: L("Foto fehlgeschlagen — einfach weiterdrehen."))
        }
    }

    private func write(_ photo: TurntableCamera.Photo, index: Int) throws {
        try photo.heic.write(to: captureFolder.appendingPathComponent(CaptureLayout.imagePath(index)))
        if let depth = photo.depth {
            try depth.encoded().write(to: captureFolder.appendingPathComponent(CaptureLayout.depthPath(index)))
        }
        // Keine Schwerkraft: Sie stünde im Kamerasystem, das Objekt dreht sich aber — und liegt
        // in Runde 3 sogar auf dem Kopf. Ein falsches „oben“ schadet mehr als keines.
        let meta = FrameMeta(gravity: [], transform: [], intrinsics: photo.intrinsics,
                             imageWidth: photo.width, imageHeight: photo.height,
                             timestamp: Date().timeIntervalSince1970)
        try JSONEncoder().encode(meta).write(to: captureFolder.appendingPathComponent(CaptureLayout.metaPath(index)))
    }

    private func show(hint text: String) {
        hint = text
        hintTask?.cancel()
        hintTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            hint = nil
        }
    }
}
