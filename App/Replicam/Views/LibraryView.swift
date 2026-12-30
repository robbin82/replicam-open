// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import SwiftUI
import ReplicamCore

struct LibraryView: View {
    @Environment(ScanLibrary.self) private var library
    @Environment(StationService.self) private var station
    @State private var newScanKind: ScanKind?
    @State private var showSettings = false
    @State private var showPartSearch = false
    @State private var path: [UUID] = []
    @State private var pendingDelete: ScanRecord?

    var body: some View {
        NavigationStack(path: $path) {
            List { PanelRows {
                // Als Abschnittskopf, nicht als Zeile: Zeilen mit runden Ecken schneiden den Schein ab.
                Section {} header: { Wordmark() }
                if !station.isPaired {
                    Section {
                        Button { showSettings = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "desktopcomputer").font(.title2).foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Mac koppeln").font(.grotesk(.headline, .semibold)).foregroundStyle(.primary)
                                    Text("Einmal den QR-Code scannen — dann rechnet der Mac die Modelle.")
                                        .font(.grotesk(.caption)).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section {
                    HStack(spacing: 10) {
                        ForEach([ScanKind.object, .turntable, .room], id: \.self) { kind in
                            ModeCard(kind: kind) { newScanKind = kind }
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } header: { SectionLabel("Neuer Scan")
                }
                Section {
                    Button { showPartSearch = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "puzzlepiece.extension").font(.title2).foregroundStyle(Theme.ice)
                                .frame(width: 52, height: 52)
                                .background(Theme.void, in: Circle())
                                .overlay(Circle().strokeBorder(Theme.accent.opacity(0.5), lineWidth: 1))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Druckbares Teil finden").font(.grotesk(.headline, .semibold)).foregroundStyle(.primary)
                                Text("Foto vom Objekt oder der Teilenummer — und fertige Modelle zum Drucken suchen.")
                                    .font(.grotesk(.caption)).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } header: { SectionLabel("Statt scannen")
                }
                if library.scans.isEmpty {
                    ContentUnavailableView("Noch keine Scans", systemImage: "cube.transparent",
                                           description: Text("Oben die Aufnahmeart wählen."))
                        .listRowBackground(Color.clear)
                } else {
                    Section(label: "Meine Scans") {
                        ForEach(library.scans) { scan in
                            NavigationLink(value: scan.id) { ScanRow(scan: scan) }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) { pendingDelete = scan } label: {
                                        Label("Löschen", systemImage: "trash")
                                    }
                                }
                                .contextMenu {
                                    Button(role: .destructive) { pendingDelete = scan } label: {
                                        Label("Scan löschen", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
            }}
            .scannerBackground()
            #if DEBUG
            // Nur für Bildschirmtests im Simulator: `SCANNER_OPEN_SCAN=<uuid>` öffnet einen Scan direkt.
            .task {
                if let id = ProcessInfo.processInfo.environment["SCANNER_OPEN_SCAN"].flatMap(UUID.init(uuidString:)) {
                    path = [id]
                }
                // `SCANNER_DEMO_PART=<foto.jpg>` öffnet „Teil finden“ mit erfundenem Ergebnis (Bildschirmfotos).
                if ProcessInfo.processInfo.environment["SCANNER_DEMO_PART"] != nil { showPartSearch = true }
                if ProcessInfo.processInfo.environment["SCANNER_DEMO_SETTINGS"] != nil { showSettings = true }
            }
            #endif
            // Der Schriftzug ersetzt den großen Titel; der Name bleibt für den Zurück-Knopf.
            .navigationTitle("Replicam")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(removing: .title)
            .navigationDestination(for: UUID.self) { ScanDetailView(scanID: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { StationBadge() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Einstellungen")
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showPartSearch) { PartSearchView() }
            .fullScreenCover(item: $newScanKind) { kind in
                NewScanFlow(kind: kind) { finishedID in
                    newScanKind = nil
                    if let finishedID { path = [finishedID] }
                }
            }
        }
        .confirmationDialog("„\(pendingDelete?.name ?? "")“ löschen?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { scan in
            Button("Löschen", role: .destructive) { station.deleteScan(scan.id) }
        } message: { _ in
            Text("Modell, Bilder und Notizen werden vom iPhone entfernt. Das lässt sich nicht rückgängig machen.")
        }
        // Außerhalb des NavigationStack: Am Listeneintrag hängend erschien die Meldung nicht,
        // solange die Detailansicht offen war — „Auf dem Mac berechnen“ wirkte dann tot.
        .alert("Hinweis", isPresented: Binding(get: { station.lastError != nil },
                                                set: { if !$0 { station.lastError = nil } })) {
            Button("OK") { station.lastError = nil }
        } message: {
            Text(station.lastError ?? "")
        }
    }
}

extension ScanKind: @retroactive Identifiable {
    public var id: String { rawValue }
}

struct ScanRow: View {
    @Environment(ScanLibrary.self) private var library
    let scan: ScanRecord

    var body: some View {
        HStack(spacing: 14) {
            Image(scan.kind.artwork)
                .resizable().scaledToFill()
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
            VStack(alignment: .leading, spacing: 6) {
                Text(scan.name).font(.grotesk(.headline, .semibold)).lineLimit(1)
                status
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder private var status: some View {
        if let activity = library.activity[scan.id] {
            ProgressView(value: activity.fraction) { Text(activity.stage).font(.grotesk(.caption)) }
                .tint(Theme.accent)
        } else {
            switch scan.status {
            case .captured: StatusPill(text: L("Wartet auf den Mac"), color: Theme.muted)
            case .processing: StatusPill(text: L("Wird berechnet"), color: Theme.accent)
            case .ready:
                StatusPill(text: scan.report?.dimensions.map(MeasurementFormatting.format) ?? L("Fertig"),
                           color: Theme.ice)
            case .failed: StatusPill(text: scan.failureReason ?? L("Fehlgeschlagen"),
                                     color: Theme.alert)
            }
        }
    }
}

/// Zeigt, ob die Replicam-Station erreichbar ist.
struct StationBadge: View {
    @Environment(StationService.self) private var station

    var body: some View {
        let (text, color): (String, Color) = !station.isPaired ? (L("Kein Mac"), Theme.muted)
            : station.isStationVisible ? (L("Mac bereit"), Theme.ice)
            : station.remoteEndpoint != nil ? (L("Über Tailscale"), Theme.accent) : (L("Mac offline"), Theme.amber)
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7).shadow(color: color, radius: 3)
            Text(text).monoCaps(12)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
            // Ohne fixedSize quetscht die Symbolleiste den Text zeilenweise in einen runden Knopf.
            .fixedSize()
    }
}
