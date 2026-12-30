// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import SwiftUI
import VisionKit
import ReplicamCore

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(StationService.self) private var station
    @Environment(ScanLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var scanning = false
    @State private var pairError: String?

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form { PanelRows {
                Section {
                    if let secret = station.secret {
                        LabeledContent("Gekoppelt mit", value: secret.station)
                        LabeledContent("Im WLAN", value: station.isStationVisible ? L("erreichbar") : L("nicht gefunden"))
                        LabeledContent("Unterwegs", value: secret.host ?? L("keine Adresse — mit Tailscale neu koppeln"))
                        Button("Neu koppeln") { scanning = true }
                        Button("Kopplung entfernen", role: .destructive) { station.unpair() }
                    } else {
                        Button { scanning = true } label: { Label("Mac koppeln", systemImage: "qrcode.viewfinder") }
                    }
                } header: { SectionLabel("Mac (Replicam-Station)") } footer: { SectionFooter {
                    Text("Auf dem Mac `replicam pair` ausführen und den QR-Code scannen. Die Verbindung ist verschlüsselt. Im WLAN findet die App den Mac selbst, unterwegs über Tailscale (auf iPhone und Mac aktiv).")
                }}
                if let pairError { Text(pairError).foregroundStyle(Theme.alert) }

                if station.isPaired { VisionModelSection() }

                Section {
                    Picker("Qualität", selection: $settings.preset) {
                        ForEach(QualityPreset.allCases, id: \.self) { Text($0.displayName) }
                    }
                } header: { SectionLabel("Berechnung") } footer: { SectionFooter {
                    Text(presetExplanation)
                }}

                Section(label: "Export-Formate") {
                    ForEach(ExportFormat.allCases, id: \.self) { format in
                        Toggle(format.displayName, isOn: Binding(
                            get: { settings.exports.contains(format) || format == .usdz },
                            set: { on in if on { settings.exports.insert(format) } else { settings.exports.remove(format) } }))
                        .disabled(format == .usdz)
                    }
                }

                Section {
                    Toggle("Vierecksnetz (Quad-Mesh)", isOn: $settings.quadMesh)
                    Toggle("Rohbilder behalten", isOn: $settings.keepRawImages)
                } header: { SectionLabel("Profi") } footer: { SectionFooter {
                    Text("Quad-Mesh erleichtert die Weiterbearbeitung in Blender. Mit „Rohbilder behalten“ bleiben die Aufnahmen nach dem Berechnen erhalten, z. B. für andere Photogrammetrie-Software — sie kosten viel Speicher.")
                }}

                Section(label: "Speicher") {
                    LabeledContent("Belegt", value: ByteCountFormatter.string(fromByteCount: library.size(of: library.root), countStyle: .file))
                }

                Section {
                    LabeledContent("Version", value: Self.appVersion)
                    Link(destination: URL(string: ProductInfo.website)!) {
                        Label("nexus-void.com", systemImage: "globe")
                    }
                } footer: { SectionFooter {
                    Text(ProductInfo.copyright)
                }}
            }}
            .scannerBackground()
            .navigationTitle("Einstellungen")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .sheet(isPresented: $scanning) {
                QRScannerView { code in
                    scanning = false
                    do { try station.pair(with: code); pairError = nil } catch {
                        pairError = error.localizedDescription
                    }
                }
                .ignoresSafeArea()
            }
        }
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private var presetExplanation: String {
        switch settings.preset {
        case .maximum: L("Höchste Genauigkeit: bis zu 3 Mio. Polygone und 8K/16K-Texturen mit Normal-, Rauheits- und Okklusionskarten. Dauert je nach Bildzahl 10–60 Minuten.")
        case .high: L("Sehr gut und deutlich schneller.")
        case .preview: L("Schnelle Kontrolle, ob die Aufnahme taugt.")
        }
    }
}

/// QR-Scanner über VisionKit.
struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           qualityLevel: .balanced, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var delivered = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard !delivered, let text = code.payloadStringValue, text.hasPrefix("replicam://") else { continue }
                delivered = true
                scanner.stopScanning()
                onCode(text)
            }
        }
    }
}
