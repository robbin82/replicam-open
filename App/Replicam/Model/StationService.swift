// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Network
import Observation
import RealityKit
import UIKit
import UserNotifications
import ReplicamCore
import ReplicamTransport

/// Verbindung zur Replicam-Station auf dem Mac: finden, Aufträge schicken, Ergebnis holen,
/// prüfen und danach aufräumen.
@MainActor
@Observable
final class StationService {
    private(set) var secret: PairingSecret?
    /// Per Bonjour gefunden — nur im selben WLAN.
    private(set) var localEndpoint: NWEndpoint?
    private(set) var running: Set<UUID> = [] { didSet { updateScreenLock() } }
    /// Aufnahme läuft (NewScanFlow) — dabei berührt niemand das Display.
    var capturing = false { didSet { updateScreenLock() } }

    /// Bildschirm bleibt an, solange aufgenommen oder ein Auftrag übertragen wird: Geht er aus,
    /// friert iOS die App ein und die Verbindung zum Mac reißt ab.
    private func updateScreenLock() {
        UIApplication.shared.isIdleTimerDisabled = capturing || !running.isEmpty
    }
    var lastError: String?

    private let library: ScanLibrary
    private let settings: AppSettings
    private var browseTask: Task<Void, Never>?

    var isPaired: Bool { secret != nil || Self.demo }
    var isStationVisible: Bool { localEndpoint != nil || Self.demo }

    /// Nur für Bildschirmfotos im Simulator (`SCANNER_DEMO=1`): tut so, als wäre ein Mac gekoppelt
    /// und erreichbar, ohne je eine Verbindung aufzubauen.
    #if DEBUG
    static let demo = ProcessInfo.processInfo.environment["SCANNER_DEMO"] != nil
    #else
    static let demo = false
    #endif

    /// Feste Adresse aus dem QR-Code (Tailscale) — ob sie erreichbar ist, zeigt erst der Verbindungsversuch.
    var remoteEndpoint: NWEndpoint? {
        guard let host = secret?.host, let port = secret?.port.flatMap(NWEndpoint.Port.init(rawValue:)) else { return nil }
        return .hostPort(host: NWEndpoint.Host(host), port: port)
    }

    /// Im WLAN direkt, sonst über die feste Adresse.
    var endpoint: NWEndpoint? { localEndpoint ?? remoteEndpoint }

    init(library: ScanLibrary, settings: AppSettings) {
        self.library = library
        self.settings = settings
        self.secret = PairingStore.load()
        startBrowsing()
    }

    // MARK: - Kopplung

    func pair(with code: String) throws {
        let parsed = try PairingSecret.parse(code)
        try PairingStore.save(parsed)
        secret = parsed
        localEndpoint = nil
        startBrowsing()
    }

    func unpair() {
        PairingStore.remove()
        secret = nil
        localEndpoint = nil
        browseTask?.cancel()
    }

    private func startBrowsing() {
        browseTask?.cancel()
        guard let name = secret?.station else { return }
        browseTask = Task { [weak self] in
            for await found in StationBrowser().results() {
                guard let self, !Task.isCancelled else { return }
                self.localEndpoint = found[name]
                if self.localEndpoint != nil { self.resumePending() }
            }
        }
    }

    // MARK: - Aufträge

    /// Scans, die beim Beenden der App noch beim Mac lagen, wieder aufnehmen.
    func resumePending() {
        guard !Self.demo else { return }
        for scan in library.scans where scan.status == .processing && !running.contains(scan.id) {
            process(scan.id)
        }
    }

    /// Was ein Auftrag beim Mac tun soll.
    enum Action: Sendable {
        /// Bilder hochladen (falls nötig) und rechnen lassen — oder laufenden Auftrag weiterverfolgen.
        case submit(ReconstructionPlan)
        /// Fertiges Modell mit Maßstab/Zuschnitt/Drehung neu rechnen.
        case refine(ModelAdjustment)
    }

    func process(_ id: UUID) {
        guard let scan = library.scans.first(where: { $0.id == id }) else { return }
        guard let plan = scan.plan else {
            lastError = L("Zu diesem Scan fehlt der Rechenplan — bitte neu aufnehmen.")
            return
        }
        start(id, .submit(plan))
    }

    func refine(_ id: UUID, adjustment: ModelAdjustment) {
        start(id, .refine(adjustment))
    }

    /// Scan abschließen: Der Mac löscht Bilder und Checkpoint sofort. Klappt das nicht (Mac aus),
    /// räumt er nach Ablauf der Frist ohnehin selbst auf — deshalb nur protokollieren.
    func release(_ id: UUID) {
        library.update(id) { $0.released = true }
        guard let secret, let endpoint else { return }
        Task {
            let client = StationClient(connection: FramedConnection(endpoint: endpoint, secret: secret))
            defer { Task { await client.close() } }
            do {
                _ = try await client.connect(device: UIDevice.current.name)
                try await client.release(jobID: id)
            } catch {
                appLog.info("Abschließen nicht gemeldet, der Mac räumt nach Fristende auf: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Scan ganz entfernen. Liegen auf dem Mac noch Rohdaten (Nachbearbeitungsfrist), werden
    /// sie mit freigegeben — sonst blieben sie bis zum Fristende liegen.
    func deleteScan(_ id: UUID) {
        if library.scans.first(where: { $0.id == id })?.refinableUntil != nil { release(id) }
        library.delete(id)
    }

    // MARK: - Mac fernsteuern

    /// Druck-STL auf dem Mac im Slicer öffnen; liefert den Dateinamen dort.
    func openInSlicer(_ id: UUID, name: String) async throws -> String {
        try await withClient { try await $0.openInSlicer(jobID: id, name: name) }
    }

    func visionModels() async throws -> (models: [VisionModel], selected: String) {
        if Self.demo {
            return ([VisionModel(name: "big-vision:cloud", destination: "ollama.com"), VisionModel(name: "qwen4:35b-a3b-nvfp4")],
                    "qwen4:35b-a3b-nvfp4")
        }
        return try await withClient { try await $0.visionModels() }
    }

    func selectVisionModel(_ name: String) async throws -> (models: [VisionModel], selected: String) {
        try await withClient { try await $0.selectVisionModel(name) }
    }

    /// Foto vom Bildmodell erkennen lassen. `accepting` nur nach ausdrücklicher Zustimmung zu diesem Ziel.
    func identifyPart(jpeg: Data, accepting destination: String?) async throws -> StationClient.IdentifyReply {
        try await withClient { try await $0.identifyPart(jpeg: jpeg, accepting: destination) }
    }

    /// Teilesuche im Browser des Macs öffnen.
    func openSearchOnMac(_ site: PartSearch.Site, query: String) async throws {
        try await withClient { try await $0.openSearch(site: site, query: query) }
    }

    private struct NotPaired: LocalizedError {
        let errorDescription: String?
    }

    private func withClient<T>(_ body: (StationClient) async throws -> T) async throws -> T {
        guard let secret, let endpoint else { throw NotPaired(errorDescription: connectionHint) }
        let client = StationClient(connection: FramedConnection(endpoint: endpoint, secret: secret))
        defer { Task { await client.close() } }
        _ = try await client.connect(device: UIDevice.current.name)
        return try await body(client)
    }

    private var connectionHint: String {
        secret == nil ? L("Noch kein Mac gekoppelt — Einstellungen → Mac koppeln.")
                      : L("Replicam-Station nicht gefunden. Läuft sie auf dem Mac und ist das iPhone im selben WLAN? Für unterwegs am Mac `replicam pair` mit Tailscale neu koppeln.")
    }

    private func start(_ id: UUID, _ action: Action) {
        guard !running.contains(id) else { return }
        guard let secret, let endpoint else {
            lastError = connectionHint
            return
        }
        running.insert(id)
        library.update(id) { $0.status = .processing; $0.failureReason = nil }
        Self.requestNotificationPermission()

        Task {
            let background = UIApplication.shared.beginBackgroundTask(withName: "Scan-Auftrag")
            defer {
                UIApplication.shared.endBackgroundTask(background)
                running.remove(id)
                library.activity[id] = nil
            }
            do {
                try await run(id: id, action: action, secret: secret, endpoint: endpoint)
            } catch {
                appLog.error("Auftrag \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                // Verbindungsfehler lassen den Scan in Bearbeitung — der Mac rechnet ggf. weiter.
                lastError = error.localizedDescription
            }
        }
    }

    private func run(id: UUID, action: Action, secret: PairingSecret, endpoint: NWEndpoint) async throws {
        let client = StationClient(connection: FramedConnection(endpoint: endpoint, secret: secret))
        defer { Task { await client.close() } }
        _ = try await client.connect(device: UIDevice.current.name)

        let stageProgress: @Sendable (JobStage, Double) -> Void = { [weak self] stage, f in
            Task { @MainActor in self?.library.activity[id] = .init(stage: stage.displayName, fraction: f) }
        }
        var outcome: JobOutcome?
        switch action {
        case .submit(let plan):
            outcome = try await client.submit(jobID: id, plan: plan, captureFolder: library.captureFolder(id),
                                              progress: { f in stageProgress(.receiving, f) })
        case .refine(let adjustment):
            try await client.refine(jobID: id, adjustment: adjustment)
        }
        if outcome == nil {
            outcome = try await client.waitForResult(jobID: id, progress: stageProgress)
        }

        switch outcome {
        case .failed(let reason)?:
            if case .refine = action, library.modelURL(forID: id) != nil {
                // Das bisherige Modell bleibt gültig — nur die Nachbearbeitung ging schief.
                library.update(id) { $0.status = .ready }
                lastError = reason
            } else {
                library.update(id) { $0.status = .failed; $0.failureReason = reason }
            }
            Self.notify(title: L("Scan fehlgeschlagen"), body: reason)
        case .finished(let qualityReport, let files)?:
            try await deliver(id: id, report: qualityReport, files: files, client: client)
        case nil:
            break
        }
    }

    /// Lädt herunter, prüft, speichert — und löscht erst danach die Aufnahmebilder.
    private func deliver(id: UUID, report: QualityReport, files: [FileInfo], client: StationClient) async throws {
        // Nicht vorher leeren: Ein abgebrochener Download setzt hier wieder an.
        let incoming = library.folder(id).appendingPathComponent("model-incoming", isDirectory: true)
        try await client.download(jobID: id, files: files, to: incoming) { f in
            Task { @MainActor [weak self] in self?.library.activity[id] = .init(stage: L("Modell wird geladen"), fraction: f) }
        }

        let usdz = files.first { $0.name.hasSuffix(".usdz") }
        let usdzURL = usdz.map { incoming.appendingPathComponent($0.name) }
        let evidence = CleanupPolicy.ModelEvidence(
            fileExists: usdzURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
            byteCount: usdz?.size ?? 0,
            checksumMatches: true, // `download` bricht bei falscher Prüfsumme bereits ab
            loadable: await Self.isLoadable(usdzURL))

        guard evidence.fileExists, evidence.loadable else {
            do { try FileManager.default.removeItem(at: incoming) } catch {
                appLog.warning("Defekter Download nicht gelöscht: \(error.localizedDescription, privacy: .public)")
            }
            library.update(id) { $0.status = .failed; $0.failureReason = L("Modell kam beschädigt an — bitte erneut berechnen.") }
            return
        }

        let target = library.modelFolder(id)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: incoming, to: target)
        library.update(id) {
            $0.status = .ready
            $0.report = report
            $0.modelFiles = files.map(\.name)
            if $0.deliveredAt == nil { $0.deliveredAt = Date() }
            if report.adjustment == nil, let h = report.dimensions?.height { $0.originalHeight = h }
        }
        try await client.acknowledge(jobID: id)
        guard library.scans.first(where: { $0.id == id })?.imagesDeleted == false else {
            Self.notify(title: L("Modell fertig"), body: L("„\(library.scans.first { $0.id == id }?.name ?? "Scan")“ ist aktualisiert."))
            return
        }

        switch CleanupPolicy.decide(evidence: evidence, keepRawImages: settings.keepRawImages) {
        case .deleteImages:
            library.deleteCapture(id)
        case .keepImages(let reason):
            appLog.info("Bilder bleiben: \(reason, privacy: .public)")
        }
        let name = library.scans.first { $0.id == id }?.name ?? L("Scan")
        Self.notify(title: L("Modell fertig"), body: L("„\(name)“ ist bereit."))
    }

    static func isLoadable(_ url: URL?) async -> Bool {
        guard let url else { return false }
        do {
            _ = try await Entity(contentsOf: url)
            return true
        } catch {
            appLog.warning("Modell nicht ladbar: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: - Mitteilungen

    static func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error { appLog.info("Mitteilungen: \(error.localizedDescription, privacy: .public)") }
        }
    }

    static func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString,
                                                                    content: content, trigger: nil))
    }
}
