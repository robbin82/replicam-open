// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import SwiftUI
import ReplicamCore

/// „Am Mac im Slicer öffnen“ — der Mac kopiert das Druck-STL nach Dokumente/Replicam
/// und öffnet es dort im Slicer.
struct OpenInSlicerSection: View {
    @Environment(StationService.self) private var station
    let scan: ScanRecord
    @State private var state: MacActionState = .idle

    var body: some View {
        Section {
            Button {
                state = .working
                Task {
                    do {
                        let file = try await station.openInSlicer(scan.id, name: scan.name)
                        state = .done(L("Auf dem Mac geöffnet: Dokumente › Replicam › \(file)"))
                    } catch {
                        state = .failed(error.localizedDescription)
                    }
                }
            } label: {
                Label("Am Mac im Slicer öffnen", systemImage: "printer")
            }
            .disabled(state == .working)
            MacActionStatus(state: state)
        }
    }
}

enum MacActionState: Equatable {
    case idle, working, done(String), failed(String)
}

struct MacActionStatus: View {
    let state: MacActionState

    var body: some View {
        switch state {
        case .idle: EmptyView()
        case .working: ProgressView().frame(maxWidth: .infinity)
        case .done(let text): Label(text, systemImage: "checkmark.circle").font(.grotesk(.footnote)).foregroundStyle(Theme.ice)
        case .failed(let text): Label(text, systemImage: "exclamationmark.triangle").font(.grotesk(.footnote)).foregroundStyle(Theme.alert)
        }
    }
}
