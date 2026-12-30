// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import AVFoundation
import RealityKit
import SwiftUI
import ReplicamCore

// MARK: - Objekt

struct ObjectCaptureScreen: View {
    let onDone: () -> Void
    let onCancel: () -> Void
    @State private var model: ObjectCaptureModel
    @State private var askNextPass = false

    init(captureFolder: URL, onDone: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onDone = onDone
        self.onCancel = onCancel
        _model = State(initialValue: ObjectCaptureModel(captureFolder: captureFolder))
    }

    var body: some View {
        ZStack {
            if model.session.userCompletedScanPass {
                ObjectCapturePointCloudView(session: model.session)
                    .showShotLocations(true)
                    .ignoresSafeArea()
            } else {
                ObjectCaptureView(session: model.session).ignoresSafeArea()
            }
            VStack {
                topBar
                Spacer()
                guidance
                controls.padding()
            }
        }
        .onAppear { model.start() }
        .onChange(of: model.session.userCompletedScanPass) { _, completed in
            if completed { askNextPass = true }
        }
        .onChange(of: model.session.state) { _, state in
            if case .completed = state { onDone() }
        }
        .confirmationDialog("Umrundung \(model.passes) fertig", isPresented: $askNextPass, titleVisibility: .visible) {
            Button("Objekt umdrehen und weiter") { model.nextPass(flipped: true) }
            Button("Weitere Umrundung (andere Höhe)") { model.nextPass(flipped: false) }
            Button("Fertig — an den Mac") { model.finish() }
        } message: {
            Text(model.passes < ObjectCaptureModel.recommendedPasses
                 ? L("Für höchste Genauigkeit: \(ObjectCaptureModel.recommendedPasses) Umrundungen — oben, Mitte und nach dem Umdrehen die Unterseite.")
                 : L("Genug Umrundungen für ein vollständiges Modell."))
        }
    }

    private var topBar: some View {
        HStack {
            Button("Abbrechen") { model.cancel(); onCancel() }.buttonStyle(GhostButtonStyle())
            Spacer()
            Text("\(model.shotCount) Bilder · Runde \(model.passes)")
                .font(.mono(13))
                .padding(8)
                .background(.thinMaterial, in: Capsule())
        }
        .padding()
    }

    @ViewBuilder private var guidance: some View {
        let messages = model.guidance
        if !messages.isEmpty {
            VStack(spacing: 4) { ForEach(messages, id: \.self) { Text($0) } }
                .font(.grotesk(.subheadline, .semibold))
                .hintBox(Theme.amber)
        }
    }

    @ViewBuilder private var controls: some View {
        switch model.session.state {
        case .ready:
            Button("Objekt erkennen") { _ = model.session.startDetecting() }
                .buttonStyle(NeonButtonStyle()).controlSize(.large)
        case .detecting:
            HStack {
                Button("Neu erkennen") { model.session.resetDetection() }.buttonStyle(GhostButtonStyle())
                Button("Aufnahme starten") { model.session.startCapturing() }
                    .buttonStyle(NeonButtonStyle()).controlSize(.large)
            }
        case .capturing:
            Text("Langsam um das Objekt herumgehen — die Bilder entstehen automatisch.")
                .font(.grotesk(.footnote)).multilineTextAlignment(.center)
                .padding(10).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        case .finishing:
            ProgressView("Bilder werden gesichert …").padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        case .failed(let error):
            Text("Fehler: \(error.localizedDescription)").foregroundStyle(Theme.alert)
        default:
            ProgressView()
        }
    }
}

// MARK: - Raum

struct RoomCaptureScreen: View {
    let onDone: () -> Void
    let onCancel: () -> Void
    @State private var controller: RoomCaptureController

    init(captureFolder: URL, tuning: CaptureTuning, onDone: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onDone = onDone
        self.onCancel = onCancel
        _controller = State(initialValue: RoomCaptureController(captureFolder: captureFolder, tuning: tuning))
    }

    var body: some View {
        ZStack {
            ARViewContainer(view: controller.arView).ignoresSafeArea()
            VStack {
                HStack {
                    Button("Abbrechen") { controller.cancel(); onCancel() }.buttonStyle(GhostButtonStyle())
                    Spacer()
                    Text("\(controller.framesSaved) / \(RoomCaptureController.targetImages) Bilder")
                        .font(.mono(13))
                        .padding(8).background(.thinMaterial, in: Capsule())
                }
                .padding()
                Spacer()
                if let guidance = controller.guidance {
                    Text(guidance)
                        .font(.grotesk(.subheadline, .semibold))
                        .hintBox(Theme.amber)
                }
                Text(controller.framesSaved < RoomCaptureController.minimumImages
                     ? L("Langsam durch den Raum gehen, Wände, Boden und Decke abfahren. Ab \(RoomCaptureController.minimumImages) Bildern geht „Fertig“.")
                     : L("Langsam durch den Raum gehen, Wände, Boden und Decke abfahren. Das Netz zeigt, was erfasst ist."))
                    .font(.grotesk(.footnote)).multilineTextAlignment(.center)
                    .padding(10).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                Button {
                    Task {
                        _ = await controller.finish()
                        onDone()
                    }
                } label: {
                    Label("Fertig", systemImage: "checkmark").frame(maxWidth: .infinity)
                }
                .buttonStyle(NeonButtonStyle()).controlSize(.large)
                .disabled(controller.framesSaved < RoomCaptureController.minimumImages || controller.state == .saving)
                .padding()
            }
        }
        .onAppear { controller.start() }
    }
}

struct ARViewContainer: UIViewRepresentable {
    let view: ARView
    func makeUIView(context: Context) -> ARView { view }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

// MARK: - Drehteller

struct TurntableCaptureScreen: View {
    let onDone: () -> Void
    let onCancel: () -> Void
    @State private var model: TurntableCaptureModel

    init(captureFolder: URL, tuning: CaptureTuning, onDone: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onDone = onDone
        self.onCancel = onCancel
        _model = State(initialValue: TurntableCaptureModel(captureFolder: captureFolder, tuning: tuning))
    }

    var body: some View {
        ZStack {
            CameraPreview(session: model.camera.session).ignoresSafeArea()
            VStack(spacing: 10) {
                HStack {
                    Button("Abbrechen") { model.stop(); onCancel() }.buttonStyle(GhostButtonStyle())
                    Spacer()
                    if let info = model.cameraInfo {
                        Text(info).monoCaps(12).padding(6).background(.thinMaterial, in: Capsule())
                    }
                }
                .padding()
                Spacer()
                if case .failed(let message) = model.phase {
                    Text(message).font(.grotesk(.subheadline, .semibold)).hintBox(Theme.alert)
                }
                if let hint = model.hint {
                    Text(hint)
                        .font(.grotesk(.subheadline, .semibold))
                        .hintBox(Theme.amber)
                }
                VStack(spacing: 8) {
                    Text(model.ring.title).font(.grotesk(.headline, .semibold))
                    ProgressView(value: Double(min(model.countInRing, model.target)), total: Double(model.target))
                    Text(model.status).font(.mono(15, relativeTo: .subheadline))
                    Text(model.ring.instruction).font(.grotesk(.footnote)).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                }
                .padding(12)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal)
                HStack {
                    if model.ring != TurntableRing.allCases.last {
                        Button("Nächste Runde") { model.nextRing() }
                            .buttonStyle(GhostButtonStyle()).controlSize(.large)
                            .disabled(model.countInRing < 12)
                    }
                    Button { model.togglePause() } label: {
                        Label(model.isPaused ? "Weiter" : "Pause",
                              systemImage: model.isPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(GhostButtonStyle()).controlSize(.large)
                    .disabled(model.phase != .ready)
                    Button {
                        model.stop()
                        onDone()
                    } label: {
                        Label("Fertig (\(model.framesSaved))", systemImage: "checkmark").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(NeonButtonStyle()).controlSize(.large)
                    .disabled(model.framesSaved < TurntableCaptureModel.minimumImages)
                }
                .padding([.horizontal, .bottom])
            }
        }
        .task { await model.start() }
        .onDisappear { model.stop() }
    }
}

/// Kamerabild einer `AVCaptureSession`.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
