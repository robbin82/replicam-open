// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import ARKit
import RealityKit
import SwiftUI
import ReplicamCore

/// Ablauf eines neuen Scans: Testbild → Aufnahme → an den Mac.
struct NewScanFlow: View {
    @Environment(ScanLibrary.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(StationService.self) private var station

    let kind: ScanKind
    /// `nil` = abgebrochen, sonst ID des neuen Scans.
    let onFinish: (UUID?) -> Void

    enum Step { case testShot, capture }
    @State private var step: Step = .testShot
    @State private var record: ScanRecord?
    @State private var tuning = CaptureTuning()
    @State private var error: String?

    var body: some View {
        Group {
            if let record {
                switch step {
                case .testShot:
                    TestShotScreen(kind: kind) { assessment in
                        tuning = assessment?.tuning ?? CaptureTuning()
                        step = .capture
                    } onCancel: { cancel() }
                case .capture:
                    switch kind {
                    case .object:
                        ObjectCaptureScreen(captureFolder: library.captureFolder(record.id),
                                            onDone: { complete(record) }, onCancel: { cancel() })
                    case .turntable:
                        TurntableCaptureScreen(captureFolder: library.captureFolder(record.id), tuning: tuning,
                                               onDone: { complete(record) }, onCancel: { cancel() })
                    case .room:
                        RoomCaptureScreen(captureFolder: library.captureFolder(record.id), tuning: tuning,
                                          onDone: { complete(record) }, onCancel: { cancel() })
                    }
                }
            } else if let error {
                ContentUnavailableView("Scan nicht möglich", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
                    .overlay(alignment: .topTrailing) { Button("Schließen") { onFinish(nil) }.padding() }
            } else {
                ProgressView()
            }
        }
        .task { prepare() }
        // Während der ganzen Aufnahme darf der Bildschirm nicht ausgehen — beim Herumgehen
        // berührt niemand das Display, am Drehteller steht das iPhone im Stativ.
        .onAppear { station.capturing = true }
        .onDisappear { station.capturing = false }
    }

    private func prepare() {
        guard record == nil else { return }
        let supported = switch kind {
        case .object: ObjectCaptureModel.isSupported
        case .turntable: TurntableCamera.isSupported
        case .room: RoomCaptureController.isSupported
        }
        guard supported else {
            error = L("Dieses Gerät unterstützt die Aufnahme nicht (LiDAR erforderlich).")
            return
        }
        do { record = try library.create(kind: kind) } catch {
            self.error = error.localizedDescription
        }
    }

    private func cancel() {
        if let record { library.delete(record.id) }
        onFinish(nil)
    }

    /// Aufnahme fertig: Plan erstellen, speichern und sofort an den Mac schicken.
    private func complete(_ record: ScanRecord) {
        let count = (try? FileManager.default.contentsOfDirectory(
            atPath: library.captureFolder(record.id).appendingPathComponent(CaptureLayout.images).path).count) ?? 0
        let plan = ReconstructionPlanner.plan(kind: kind, imageCount: count, tuning: tuning,
                                              options: settings.plannerOptions)
        library.update(record.id) {
            $0.plan = plan
            $0.imageCount = count
        }
        station.process(record.id)
        onFinish(record.id)
    }
}

// MARK: - Testbild

struct TestShotScreen: View {
    let kind: ScanKind
    let onContinue: (CaptureAssessment?) -> Void
    let onCancel: () -> Void
    @State private var model: TestShotModel

    init(kind: ScanKind, onContinue: @escaping (CaptureAssessment?) -> Void, onCancel: @escaping () -> Void) {
        self.kind = kind
        self.onContinue = onContinue
        self.onCancel = onCancel
        _model = State(initialValue: TestShotModel(kind: kind))
    }

    var body: some View {
        ZStack {
            ARSessionView(session: model.session).ignoresSafeArea()
            VStack {
                HStack {
                    Button("Abbrechen", action: onCancel).buttonStyle(GhostButtonStyle())
                    Spacer()
                }
                .padding()
                Spacer()
                panel
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .padding()
            }
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    @ViewBuilder private var panel: some View {
        if let a = model.assessment {
            VStack(alignment: .leading, spacing: 12) {
                if a.isPerfect {
                    Label("Bedingungen ideal", systemImage: "checkmark.seal.fill").font(.grotesk(.headline, .semibold)).foregroundStyle(Theme.ice)
                } else {
                    HintsList(hints: a.hints)
                }
                HStack {
                    Button("Erneut prüfen") { model.retry() }.buttonStyle(GhostButtonStyle())
                    Spacer()
                    Button(a.canProceed ? "Aufnahme starten" : "Trotzdem starten") {
                        model.stop()
                        onContinue(a)
                    }
                    .buttonStyle(NeonButtonStyle(warning: !a.canProceed))
                }
            }
        } else {
            HStack(spacing: 12) {
                ProgressView()
                Text(kind.isObject ? L("Objekt ins Bild nehmen — Licht wird geprüft …")
                                   : L("In den Raum halten — Licht wird geprüft …"))
            }
        }
    }
}

struct HintsList: View {
    let hints: [CaptureHint]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(hints) { hint in
                VStack(alignment: .leading, spacing: 2) {
                    Label(hint.title, systemImage: icon(hint.severity))
                        .font(.grotesk(.headline, .semibold))
                        .foregroundStyle(color(hint.severity))
                    Text(hint.advice).font(.grotesk(.subheadline))
                }
            }
        }
    }

    private func icon(_ s: CaptureHint.Severity) -> String {
        switch s {
        case .blocker: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .tip: "lightbulb.fill"
        }
    }

    private func color(_ s: CaptureHint.Severity) -> Color {
        switch s {
        case .blocker: Theme.alert
        case .warning: Theme.amber
        case .tip: Theme.ice
        }
    }
}

/// Kamerabild einer ARSession (ohne eigene Konfiguration).
struct ARSessionView: UIViewRepresentable {
    let session: ARSession

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        view.session = session
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}
