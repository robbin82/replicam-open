// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import SwiftUI
import Vision
import ReplicamCore

/// Druckbares Teil finden: Das iPhone liest Teilenummern selbst, ein Bildmodell über den Mac erkennt
/// (falls eingerichtet) das Objekt. Beides wird zu Suchbegriffen für die Druckarchive.
struct PartSearchView: View {
    @Environment(StationService.self) private var station
    @Environment(\.dismiss) private var dismiss
    @State private var showCamera = false
    @State private var photo: UIImage?
    @State private var query = ""
    @State private var candidates: [String] = []
    @State private var macState: MacActionState = .idle
    @State private var identification: PartIdentification?
    @State private var identifyState: MacActionState = .idle
    @State private var consent: ExternalConsent?

    var body: some View {
        NavigationStack {
            Form { PanelRows {
                photoSection
                if photo != nil { identifiedSection }
                Section(label: "Suchbegriff") {
                    TextField("Teilenummer oder Bezeichnung", text: $query)
                        .autocorrectionDisabled()
                    if !candidates.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(candidates, id: \.self) { c in
                                    Button(c) { query = c }.buttonStyle(GhostButtonStyle(caps: false))
                                }
                            }
                        }
                    }
                }
                searchSection
            }}
            .navigationTitle("Teil finden")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
            }
            .scannerBackground()
            #if DEBUG
            .task {
                guard let path = ProcessInfo.processInfo.environment["SCANNER_DEMO_PART"],
                      let image = UIImage(contentsOfFile: path) else { return }
                photo = image
                identification = PartIdentification(object: L("Winkelhalterung"), searchTerms: ["L-bracket", "angle bracket", "corner bracket"])
                candidates = identification?.queries ?? []
                query = candidates.first ?? ""
            }
            #endif
            .alert("Foto verlässt deinen Mac", isPresented: Binding(get: { consent != nil }, set: { if !$0 { consent = nil } }),
                   presenting: consent) { request in
                Button("Nicht senden", role: .cancel) {}
                Button("Trotzdem senden") { identify(request.jpeg, accepting: request.destination) }
            } message: { request in
                Text("Das eingestellte Bildmodell läuft nicht auf deinem Mac. Das Foto würde gesendet an: \(request.destination). Dort gelten die Datenschutzregeln des Betreibers. Sende keine Fotos mit Personen, Adressen oder vertraulichen Dingen.")
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker { image in
                    showCamera = false
                    if let image { analyze(image) }
                }
                .ignoresSafeArea()
            }
        }
    }

    private var photoSection: some View {
        Section {
            if let photo {
                // Helle Fotos auf 90 % gedimmt, damit sie nicht aus dem Dunkel springen.
                Image(uiImage: photo).resizable().scaledToFit().brightness(-0.1).frame(maxHeight: 220)
                    .frame(maxWidth: .infinity)
            }
            Button {
                showCamera = true
            } label: {
                Label(photo == nil ? "Foto aufnehmen" : "Neues Foto", systemImage: "camera")
            }
        } footer: { SectionFooter {
            Text("Das ganze Teil oder nur die aufgedruckte Teilenummer — beides geht.")
        }}
    }

    private var identifiedSection: some View {
        Section(label: "Erkannt") {
            if let identification {
                LabeledContent("Objekt", value: identification.object.isEmpty ? "–" : identification.object)
                if !identification.brand.isEmpty { LabeledContent("Marke", value: identification.brand) }
                if !identification.partNumbers.isEmpty {
                    LabeledContent("Teilenummer", value: identification.partNumbers.joined(separator: ", "))
                }
            }
            MacActionStatus(state: identifyState)
        }
    }

    private var searchSection: some View {
        Section {
            ForEach(PartSearch.Site.allCases) { site in
                HStack {
                    if let url = site.url(for: query) {
                        Link(destination: url) { Label(site.title, systemImage: "magnifyingglass") }
                    } else {
                        Label(site.title, systemImage: "magnifyingglass").foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Am Mac") { openOnMac(site) }
                        .buttonStyle(GhostButtonStyle())
                        .disabled(site.url(for: query) == nil || macState == .working)
                }
            }
            MacActionStatus(state: macState)
        } header: { SectionLabel("Druckbare Modelle suchen")
        } footer: { SectionFooter {
            Text("„Am Mac“ zeigt die Suche im Browser deines Macs.")
        }}
    }

    private func analyze(_ image: UIImage) {
        photo = image
        candidates = PartSearch.candidates(from: Self.recognizeText(in: image))
        query = candidates.first ?? ""
        identification = nil
        identifyState = .idle
        // Ohne Mac bleibt es bei der Texterkennung auf dem iPhone.
        guard station.isPaired else { return }
        guard let jpeg = Self.jpeg(image) else {
            identifyState = .failed(L("Foto ließ sich nicht umwandeln."))
            return
        }
        identify(jpeg, accepting: nil)
    }

    private func identify(_ jpeg: Data, accepting destination: String?) {
        identifyState = .working
        Task {
            do {
                switch try await station.identifyPart(jpeg: jpeg, accepting: destination) {
                case .needsConsent(let destination):
                    identifyState = .idle
                    consent = ExternalConsent(destination: destination, jpeg: jpeg)
                case .identified(let result):
                    identification = result
                    identifyState = .idle
                    // Aufgedruckte Nummern vom iPhone bleiben vorn — sie sind gelesen, nicht vermutet.
                    var seen = Set(candidates.map { $0.lowercased() })
                    candidates += result.queries.filter { seen.insert($0.lowercased()).inserted }
                    if query.isEmpty { query = candidates.first ?? "" }
                }
            } catch {
                identifyState = .failed(error.localizedDescription)
            }
        }
    }

    /// Offene Rückfrage: Das Foto würde den eigenen Mac verlassen.
    private struct ExternalConsent {
        let destination: String
        let jpeg: Data
    }

    private func openOnMac(_ site: PartSearch.Site) {
        macState = .working
        Task {
            do {
                try await station.openSearchOnMac(site, query: query)
                macState = .done(L("Suche auf \(site.title) am Mac geöffnet."))
            } catch {
                macState = .failed(error.localizedDescription)
            }
        }
    }

    /// Texterkennung auf dem Gerät (Vision), Zeilen von oben nach unten.
    static func recognizeText(in image: UIImage) -> [String] {
        guard let cgImage = image.cgImage else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false  // Teilenummern sind keine Wörter
        do {
            try VNImageRequestHandler(cgImage: cgImage, orientation: image.cgOrientation).perform([request])
        } catch {
            appLog.warning("Texterkennung fehlgeschlagen: \(error.localizedDescription, privacy: .public)")
            return []
        }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }


    /// Längste Kante 1600 px: genug für Aufdrucke, klein genug für einen Übertragungsblock.
    static func jpeg(_ image: UIImage) -> Data? {
        let scale = min(1, 1600 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        // Maßstab 1 = echte Pixel. Ohne das rendert iOS mit Bildschirmfaktor 3 (4800 × 3600) —
        // daran stürzte Ollama ab (wollte 134 GB anfordern).
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.8)
    }
}

private extension UIImage {
    var cgOrientation: CGImagePropertyOrientation {
        switch imageOrientation {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }
}

/// Systemkamera für ein einzelnes Foto.
struct CameraPicker: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void
        init(onFinish: @escaping (UIImage?) -> Void) { self.onFinish = onFinish }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }
}
