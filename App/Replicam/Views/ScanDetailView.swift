// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import QuickLook
import RealityKit
import SwiftUI
import ReplicamCore

struct ScanDetailView: View {
    @Environment(ScanLibrary.self) private var library
    @Environment(StationService.self) private var station
    let scanID: UUID
    @State private var quickLookURL: URL?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var fullscreen: FullscreenModel?
    @Environment(\.dismiss) private var dismiss

    private var scan: ScanRecord? { library.scans.first { $0.id == scanID } }

    var body: some View {
        if let scan {
          ScrollViewReader { proxy in
            List { PanelRows {
                Section {
                    viewer(scan).frame(height: 380)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            if let url = library.modelURL(scan) ?? previewURL(scan) {
                                Button { fullscreen = FullscreenModel(url: url, kind: scan.kind) } label: {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                }
                                .buttonStyle(GhostButtonStyle())
                                .accessibilityLabel("Vollbild")
                                .padding(10)
                            }
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                if let activity = library.activity[scan.id] {
                    Section { ProgressView(value: activity.fraction) { Text(activity.stage) } }
                }
                statusSection(scan)
                if let report = scan.report {
                    ReportSection(report: report, scan: scan)
                    if scan.canRefine() { RefineSection(scan: scan, report: report).id("refine") }
                    if let analysis = report.printAnalysis { PrintSection(analysis: analysis).id("print") }
                    if let coverage = report.coverage { CoverageSection(coverage: coverage).id("coverage") }
                }
                if scan.status == .ready { filesSection(scan) }
                Section(label: "Notizen") {
                    TextField("z. B. Maßstab, Material, Zweck", text: Binding(
                        get: { scan.notes }, set: { v in library.update(scanID) { $0.notes = v } }), axis: .vertical)
                }
            }}
            #if DEBUG
            // Nur für Bildschirmfotos im Simulator: `SCANNER_SCROLL_TO=refine|print|coverage`.
            .task {
                guard let target = ProcessInfo.processInfo.environment["SCANNER_SCROLL_TO"] else { return }
                try? await Task.sleep(for: .seconds(1))
                proxy.scrollTo(target, anchor: .top)
            }
            #endif
          }
            .scannerBackground()
            .navigationTitle(scan.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem {
                    Menu {
                        Button { newName = scan.name; renaming = true } label: { Label("Umbenennen", systemImage: "pencil") }
                        Button(role: .destructive) { confirmDelete = true } label: { Label("Scan löschen", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Aktionen")
                }
            }
            .alert("Umbenennen", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("OK") { library.update(scanID) { $0.name = newName } }
                Button("Abbrechen", role: .cancel) {}
            }
            .quickLookPreview($quickLookURL)
            .fullScreenCover(item: $fullscreen) { FullscreenModelViewer(url: $0.url, kind: $0.kind) }
            #if DEBUG
            // Nur für Bildschirmtests im Simulator: `SCANNER_FULLSCREEN=1` öffnet das Vollbild direkt.
            .task {
                if ProcessInfo.processInfo.environment["SCANNER_FULLSCREEN"] != nil,
                   let url = library.modelURL(scan) ?? previewURL(scan) {
                    fullscreen = FullscreenModel(url: url, kind: scan.kind)
                }
            }
            #endif
            .confirmationDialog("„\(scan.name)“ löschen?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) {
                    dismiss()
                    station.deleteScan(scanID)
                }
            } message: {
                Text("Modell, Bilder und Notizen werden vom iPhone entfernt. Das lässt sich nicht rückgängig machen.")
            }
        } else {
            ContentUnavailableView("Scan gelöscht", systemImage: "trash")
        }
    }

    @ViewBuilder private func viewer(_ scan: ScanRecord) -> some View {
        if let url = library.modelURL(scan) {
            ModelViewer(url: url, kind: scan.kind)
        } else if let preview = previewURL(scan) {
            ModelViewer(url: preview, kind: scan.kind).overlay(alignment: .bottom) {
                Text("LiDAR-Sofortvorschau — das fertige Modell kommt vom Mac")
                    .font(.grotesk(.caption)).padding(6).background(.thinMaterial, in: Capsule()).padding(8)
            }
        } else {
            ZStack {
                Theme.panel
                Image(systemName: scan.kind.symbolName)
                    .font(.system(size: 64)).foregroundStyle(Theme.muted)
            }
        }
    }

    private func previewURL(_ scan: ScanRecord) -> URL? {
        let url = library.folder(scan.id).appendingPathComponent(ScanLibrary.previewFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @ViewBuilder private func statusSection(_ scan: ScanRecord) -> some View {
        switch scan.status {
        case .captured, .failed:
            Section {
                if let reason = scan.failureReason {
                    Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.alert)
                }
                if scan.canSubmit {
                    Button {
                        station.process(scan.id)
                    } label: {
                        Label(scan.status == .failed ? "Erneut berechnen" : "Auf dem Mac berechnen", systemImage: "desktopcomputer")
                    }
                    .disabled(station.running.contains(scan.id))
                }
            }
        case .processing:
            if library.activity[scan.id] == nil {
                Section {
                    Label("Wird auf dem Mac berechnet. Die App holt das Modell, sobald der Mac erreichbar ist.",
                          systemImage: "gearshape.2")
                    Button("Jetzt nachfragen") { station.process(scan.id) }
                }
            }
        case .ready:
            EmptyView()
        }
    }

    @ViewBuilder private func filesSection(_ scan: ScanRecord) -> some View {
        if scan.modelFiles.contains("model.stl") {
            OpenInSlicerSection(scan: scan)
        }
        Section(label: "Dateien") {
            if let url = library.modelURL(scan) {
                Button { quickLookURL = url } label: { Label("In AR ansehen und messen", systemImage: "arkit") }
            }
            ForEach(scan.modelFiles, id: \.self) { name in
                let url = library.modelFolder(scan.id).appendingPathComponent(name)
                ShareLink(item: url) {
                    Label(name, systemImage: "square.and.arrow.up")
                }
            }
            Text("Auch in der Dateien-App unter „Auf meinem iPhone → Replicam“.")
                .font(.grotesk(.caption)).foregroundStyle(Theme.muted)
        }
    }
}

struct ReportSection: View {
    let report: QualityReport
    let scan: ScanRecord

    var body: some View {
        Section(label: "Qualität") {
            if let d = report.dimensions {
                LabeledContent("Abmessungen (B × H × T)", value: MeasurementFormatting.format(d))
            }
            LabeledContent("Bilder genutzt", value: L("\(report.imagesUsed) von \(report.imagesReceived)"))
            if report.imagesDiscardedBlurry > 0 {
                LabeledContent("Unscharf aussortiert", value: "\(report.imagesDiscardedBlurry)")
            }
            LabeledContent("Detailstufe", value: report.detail.rawValue)
            if let t = report.textureSize { LabeledContent("Textur", value: "\(t) × \(t) px") }
            if let n = report.triangles { LabeledContent("Dreiecke", value: n.formatted()) }
            LabeledContent("Rechenzeit", value: Duration.seconds(report.processingSeconds)
                .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
            LabeledContent("Berechnet auf", value: report.station)
            LabeledContent("Rohbilder", value: scan.imagesDeleted ? L("gelöscht") : L("vorhanden"))
            ForEach(report.notes, id: \.self) { Label($0, systemImage: "info.circle").font(.grotesk(.footnote)) }
        }
    }
}

/// Was die Vollbild-Ansicht zeigt.
private struct FullscreenModel: Identifiable {
    let url: URL
    let kind: ScanKind
    var id: URL { url }
}
