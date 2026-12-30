// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import SwiftUI
import ReplicamCore

/// Maßstab korrigieren, Boden abschneiden, drehen — der Mac rechnet das Modell daraufhin neu.
struct RefineSection: View {
    @Environment(StationService.self) private var station
    let scan: ScanRecord
    let report: QualityReport

    enum Axis: String, CaseIterable, Identifiable {
        case width, height, depth
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .width: "Breite"
            case .height: "Höhe"
            case .depth: "Tiefe"
            }
        }
    }

    @State private var axis: Axis = .width
    @State private var actualCentimeters = ""
    @State private var cutCentimeters: Double
    @State private var yaw: Double
    @State private var error: String?
    @State private var confirmRelease = false

    init(scan: ScanRecord, report: QualityReport) {
        self.scan = scan
        self.report = report
        _cutCentimeters = State(initialValue: (report.adjustment?.cutBottom ?? 0) * 100)
        _yaw = State(initialValue: report.adjustment?.yawDegrees ?? 0)
    }

    private var currentScale: Double { report.adjustment?.scale ?? 1 }

    private var measured: Double? {
        guard let d = report.dimensions else { return nil }
        switch axis {
        case .width: return d.width
        case .height: return d.height
        case .depth: return d.depth
        }
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("Maßstab", systemImage: "ruler").font(.grotesk(.subheadline, .semibold))
                Picker("Achse", selection: $axis) {
                    ForEach(Axis.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack {
                    Text("Im Modell \(measured.map(MeasurementFormatting.length) ?? "–"), in echt")
                        .font(.grotesk(.footnote)).foregroundStyle(Theme.muted)
                    TextField("z. B. 12,0", text: $actualCentimeters)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    Text("cm").font(.grotesk(.footnote))
                }
            }
            // Beim Raum wäre „unten“ der Fußboden — abschneiden ergibt dort keinen Sinn.
            if scan.kind.isObject, let height = scan.originalHeight {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Unten abschneiden: \(MeasurementFormatting.length(cutCentimeters / 100))",
                          systemImage: "scissors").font(.grotesk(.subheadline, .semibold))
                    Slider(value: $cutCentimeters, in: 0...(height * 50), step: 0.1)
                    Text("Entfernt Tischplatte, Drehteller oder Sockel und macht die Unterseite plan.")
                        .font(.grotesk(.caption)).foregroundStyle(Theme.muted)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("Drehen", systemImage: "rotate.3d").font(.grotesk(.subheadline, .semibold))
                Picker("Drehen", selection: $yaw) {
                    ForEach([0.0, 90, 180, 270], id: \.self) { Text("\(Int($0))°").tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.alert).font(.grotesk(.footnote)) }
            Button {
                apply()
            } label: {
                Label("Auf dem Mac neu berechnen", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
            }
            .buttonStyle(NeonButtonStyle())
            .disabled(station.running.contains(scan.id))
        } header: { SectionLabel("Nachbearbeiten")
        } footer: { SectionFooter {
            VStack(alignment: .leading, spacing: 8) {
                if let until = scan.refinableUntil {
                    Text("Möglich bis \(until.formatted(date: .abbreviated, time: .shortened)) — so lange behält der Mac die Bilder. Die Unterseite wird danach immer auf den Boden gelegt und mittig ausgerichtet.")
                }
                Button("Scan abschließen und Rohdaten auf dem Mac löschen", role: .destructive) { confirmRelease = true }
                    .foregroundStyle(Theme.alert)
            }
        }}
        .confirmationDialog("Rohdaten auf dem Mac löschen?", isPresented: $confirmRelease, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) { station.release(scan.id) }
        } message: {
            Text("Das Modell bleibt erhalten. Danach ist keine Nachbearbeitung mehr möglich.")
        }
    }

    private func apply() {
        do {
            var scale = currentScale
            let text = actualCentimeters.replacingOccurrences(of: ",", with: ".")
            if !text.isEmpty {
                guard let actual = Double(text), let measured else { throw ModelAdjustment.AdjustmentError.invalidMeasurement }
                scale = currentScale * (try ModelAdjustment.scaleFactor(measured: measured, actual: actual / 100))
            }
            error = nil
            station.refine(scan.id, adjustment: ModelAdjustment(scale: scale, cutBottom: cutCentimeters / 100,
                                                                yawDegrees: yaw))
            actualCentimeters = ""
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Aus welchen Richtungen Fotos vorliegen: 4 Höhenbänder × 12 Sektoren.
struct CoverageSection: View {
    let coverage: CoverageMap

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(CoverageMap.Band.allCases.reversed(), id: \.self) { band in
                    HStack(spacing: 3) {
                        Text(band.title).monoCaps(12).foregroundStyle(Theme.muted)
                            .frame(width: 116, alignment: .leading)
                        ForEach(0..<12, id: \.self) { sector in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(color(coverage.count(band, sector: sector)))
                                .frame(height: 16)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Abdeckung \(Int(coverage.coveredFraction() * 100)) Prozent")
            ForEach(coverage.gaps(), id: \.message) { gap in
                Label(gap.message, systemImage: "exclamationmark.circle").font(.grotesk(.footnote)).foregroundStyle(Theme.amber)
            }
        } header: { SectionLabel("Abdeckung · \(Int(coverage.coveredFraction() * 100)) %")
        } footer: { SectionFooter {
            Text("Jede Spalte ist eine Richtung rund um das Objekt. Leere Felder zeigen, wo beim nächsten Mal Bilder fehlen.")
        }}
    }

    private func color(_ count: Int) -> Color {
        switch count {
        case 0: Color.white.opacity(0.06)
        case 1: Theme.accent.opacity(0.3)
        case 2...3: Theme.accent.opacity(0.6)
        default: Theme.accent
        }
    }
}

/// Ergebnis der Druckprüfung des STL.
struct PrintSection: View {
    let analysis: PrintAnalysis

    var body: some View {
        Section {
            LabeledContent("Wasserdicht") {
                Image(systemName: analysis.isWatertight ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(analysis.isWatertight ? Theme.ice : Theme.alert)
            }
            LabeledContent("Volumen", value: (analysis.volume * 1e6).formatted(.number.precision(.fractionLength(1))) + " cm³")
            if analysis.nonManifoldEdgeCount > 0 {
                LabeledContent("Problemkanten", value: "\(analysis.nonManifoldEdgeCount)")
            }
        } header: { SectionLabel("3D-Druck")
        } footer: { SectionFooter {
            Text(analysis.isWatertight
                 ? L("Das STL ist in Millimetern, Löcher sind geschlossen, die Unterseite ist plan — direkt im Slicer öffnen.")
                 : L("Das STL hat noch offene Stellen. Viele Slicer reparieren sie beim Import."))
        }}
    }
}
