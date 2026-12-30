// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import SwiftUI
import ReplicamCore

/// Bildmodell für „Teil finden“ wählen. Die Liste kommt von der Station, die Wahl gilt dort.
struct VisionModelSection: View {
    @Environment(StationService.self) private var station
    @State private var models: [VisionModel] = []
    @State private var selected: String?
    @State private var busy = false
    @State private var error: String?
    /// Gewählt, aber noch nicht bestätigt: Fotos gingen an einen fremden Rechner.
    @State private var pending: VisionModel?

    var body: some View {
        Section {
            if let selected {
                Picker("Bildmodell", selection: Binding(get: { selected }, set: choose)) {
                    Text("Aus").tag("")
                    ForEach(models) { model in
                        Label(model.name, systemImage: model.destination == nil ? "desktopcomputer" : "cloud").tag(model.name)
                    }
                    if !selected.isEmpty, !models.contains(where: { $0.name == selected }) {
                        Text("\(selected) (nicht installiert)").tag(selected)
                    }
                }
                .disabled(busy)
                if let destination = models.first(where: { $0.name == selected })?.destination {
                    Label("Dieses Modell läuft nicht auf deinem Mac. Fotos gehen an: \(destination)", systemImage: "exclamationmark.shield")
                        .font(.grotesk(.footnote)).foregroundStyle(Theme.amber)
                }
            } else if busy {
                ProgressView()
            } else {
                Button("Modelle laden") { load() }
            }
            if let error { Text(error).font(.grotesk(.footnote)).foregroundStyle(Theme.alert) }
        } header: { SectionLabel("Fotoerkennung") } footer: { SectionFooter {
            Text("Erkennt Objekte in „Teil finden“. Zur Wahl stehen die Modelle, die in Ollama auf dem Mac eingerichtet sind und Bilder verstehen. Modelle mit Wolke laufen bei einem Anbieter im Internet.")
        }}
        .task {
            load()
            #if DEBUG
            // `SCANNER_DEMO_SETTINGS=cloud` zeigt den Datenschutzhinweis (Bildschirmfotos).
            if ProcessInfo.processInfo.environment["SCANNER_DEMO_SETTINGS"] == "cloud" {
                pending = VisionModel(name: "big-vision:cloud", destination: "ollama.com")
            }
            #endif
        }
        .alert("Foto verlässt deinen Mac", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { model in
            Button("Abbrechen", role: .cancel) {}
            Button("Trotzdem verwenden") { select(model.name) }
        } message: { model in
            Text("Das Modell „\(model.name)“ läuft nicht auf deinem Mac. Deine Fotos würden gesendet an: \(model.destination ?? ""). Dort gelten die Datenschutzregeln des Betreibers. Vor jedem Foto fragt die App noch einmal nach.")
        }
    }

    private func choose(_ name: String) {
        if let model = models.first(where: { $0.name == name }), model.destination != nil { pending = model } else { select(name) }
    }

    private func load() { run { try await station.visionModels() } }
    private func select(_ name: String) { run { try await station.selectVisionModel(name) } }

    private func run(_ request: @escaping () async throws -> (models: [VisionModel], selected: String)) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { (models, selected) = try await request() } catch { self.error = error.localizedDescription }
        }
    }
}
