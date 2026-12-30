// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import RealityKit
import SwiftUI
import ReplicamCore

/// 3D-Ansicht mit fester Hochachse: Wischen dreht um die Senkrechte und neigt in Grenzen,
/// zwei Finger zoomen, Doppeltippen setzt zurück. Räume zeigen zusätzlich den Grundriss.
struct ModelViewer: View {
    let url: URL
    let kind: ScanKind
    /// Im Vollbild reicht die 3D-Fläche bis an den Rand; Knöpfe bleiben im sicheren Bereich.
    var fullscreen = false

    @State private var camera: OrbitCamera?
    @State private var home: OrbitCamera?
    @State private var dragStart: OrbitCamera?
    @State private var zoomStart: OrbitCamera?

    var body: some View {
        OrbitView(url: url, camera: camera, onLoad: { bounds in
            // Mitte über dem Ursprung, Unterseite auf dem Boden (die Ansicht verschiebt das Modell so).
            let e = bounds.extents
            let size = Double(max(e.x, e.y, e.z))
            let start: OrbitCamera = kind == .room
                ? .room(size: size, center: [0, Double(e.y) * 0.3, 0])
                : .object(size: size, center: [0, Double(e.y) / 2, 0])
            home = start
            camera = start
            #if DEBUG
            if ProcessInfo.processInfo.environment["SCANNER_TOPVIEW"] != nil { camera?.topView() }
            #endif
        })
        .ignoresSafeArea(edges: fullscreen ? .all : [])
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    guard let start = dragStart ?? camera else { return }
                    if dragStart == nil { dragStart = start }
                    var next = start
                    next.drag(dx: value.translation.width, dy: value.translation.height)
                    camera = next
                }
                .onEnded { _ in dragStart = nil }
        )
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    guard let start = zoomStart ?? camera else { return }
                    if zoomStart == nil { zoomStart = start }
                    var next = start
                    next.zoom(by: value.magnification)
                    camera = next
                }
                .onEnded { _ in zoomStart = nil }
        )
        .onTapGesture(count: 2) { withAnimation { camera = home } }
        .overlay(alignment: .bottomTrailing) {
            if kind == .room, camera != nil {
                HStack(spacing: 8) {
                    Button { camera = home } label: { Label("3D", systemImage: "cube") }
                    Button {
                        guard var top = camera else { return }
                        top.topView()
                        camera = top
                    } label: { Label("Grundriss", systemImage: "square.grid.3x3.topleft.filled") }
                }
                .monoCaps(12)
                .buttonStyle(GhostButtonStyle())
                .padding(10)
            }
        }
        .id(url)
    }
}

/// `ARView` ohne Kamera-Feed: Nur hier wird eine eigene `PerspectiveCamera` sicher benutzt —
/// RealityView auf dem iPhone nimmt immer ihre Standardkamera (gemessen im Simulator:
/// Kameraänderungen blieben ohne Wirkung).
private struct OrbitView: UIViewRepresentable {
    let url: URL
    /// Als Wert, nicht als Closure: Nur so ruft SwiftUI bei jeder Änderung `updateUIView`.
    let camera: OrbitCamera?
    let onLoad: @MainActor (BoundingBox) -> Void

    @MainActor final class Coordinator {
        let cameraAnchor = AnchorEntity(world: .zero)
        let lens = PerspectiveCamera()
        var loadedURL: URL?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        view.environment.background = .color(UIColor(Theme.night))
        context.coordinator.lens.camera.near = 0.005
        context.coordinator.cameraAnchor.addChild(context.coordinator.lens)
        view.scene.addAnchor(context.coordinator.cameraAnchor)
        load(into: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {
        if context.coordinator.loadedURL != url { load(into: view, coordinator: context.coordinator) }
        guard let camera else { return }
        context.coordinator.lens.look(at: SIMD3<Float>(camera.target), from: SIMD3<Float>(camera.eye), relativeTo: nil)
    }

    private func load(into view: ARView, coordinator: Coordinator) {
        coordinator.loadedURL = url
        let url = url
        Task { @MainActor in
            let model: Entity
            do { model = try await Entity(contentsOf: url) } catch {
                appLog.error("Modell nicht ladbar: \(error.localizedDescription, privacy: .public)")
                return
            }
            let bounds = model.visualBounds(relativeTo: nil)
            model.position = [-bounds.center.x, -bounds.min.y, -bounds.center.z]
            let anchor = AnchorEntity(world: .zero)
            anchor.addChild(model)
            view.scene.anchors.filter { $0 !== coordinator.cameraAnchor }.forEach { view.scene.removeAnchor($0) }
            view.scene.addAnchor(anchor)
            onLoad(bounds)
        }
    }
}

/// Modell bildschirmfüllend, im Hoch- und Querformat. Gesten wie in der eingebetteten Ansicht.
struct FullscreenModelViewer: View {
    let url: URL
    let kind: ScanKind
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ModelViewer(url: url, kind: kind, fullscreen: true)
            .background(Theme.night.ignoresSafeArea())
            .overlay(alignment: .topTrailing) {
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(GhostButtonStyle())
                    .accessibilityLabel("Vollbild schließen")
                    .padding(10)
            }
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            .onAppear { OrientationLock.set(.allButUpsideDown) }
            .onDisappear { OrientationLock.set(.portrait) }
    }
}
