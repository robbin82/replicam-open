// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import SwiftUI

@main
struct ReplicamApp: App {
    /// Nur für die Drehsperre: Hochformat außer in der Vollbild-Ansicht (`OrientationLock`).
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var library: ScanLibrary
    @State private var settings: AppSettings
    @State private var station: StationService
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let library = ScanLibrary()
        let settings = AppSettings()
        _library = State(initialValue: library)
        _settings = State(initialValue: settings)
        _station = State(initialValue: StationService(library: library, settings: settings))
        Theme.configureUIKit()
    }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(library)
                .environment(settings)
                .environment(station)
                // Dunkel wie Profi-Kamera-Apps: das Motiv steht im Vordergrund, nicht die Oberfläche.
                .preferredColorScheme(.dark)
                .tint(Theme.violet)
                .font(.grotesk())
                .foregroundStyle(Theme.text)
                // Zurück aus dem Hintergrund: abgerissene Übertragungen gleich fortsetzen.
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { station.resumePending() }
                }
        }
    }
}
