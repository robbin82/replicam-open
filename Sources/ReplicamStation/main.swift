// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ModelIO
import ReplicamCore
import ReplicamTransport
import StationKit

let usage = L10n.language == "de" ? """
Replicam-Station — rechnet Scans vom iPhone auf diesem Mac.

  replicam pair             Kopplungscode (QR) anzeigen
  replicam pair --new       Neuen Schlüssel erzeugen (alte Kopplungen werden ungültig)
  replicam pair --host <n>  Adresse für unterwegs vorgeben (sonst: Tailscale-Name des Macs)
  replicam serve            Station starten (wartet auf das iPhone)
  replicam install          Beim Anmelden automatisch starten (LaunchAgent)
  replicam uninstall        Autostart entfernen
  replicam config           Einstellungen anzeigen (Bildmodell, Druckprogramm, Port)
  replicam status           Aufträge anzeigen
  replicam --version        Version und Copyright
  replicam reconstruct <aufnahmeordner> [--room|--turntable] [--preset maximum|high|preview]
                              [--export usdz,obj,stl,ply] [--out <ordner>]
                              [--detail preview|reduced|medium|full|raw|custom]
                              [--scale <faktor>] [--cut <m>] [--yaw <grad>]  Nachbearbeitung (zweiter Lauf
                              in denselben --out-Ordner nutzt den Checkpoint)
                               Aufnahme direkt rechnen, ohne iPhone-Verbindung

\(ProductInfo.copyright) · \(ProductInfo.website)
""" : """
Replicam Station — processes scans from your iPhone on this Mac.

  replicam pair             Show the pairing code (QR)
  replicam pair --new       Create a new key (existing pairings become invalid)
  replicam pair --host <n>  Set the address for remote use (default: this Mac's Tailscale name)
  replicam serve            Start the station (waits for the iPhone)
  replicam install          Start automatically at login (LaunchAgent)
  replicam uninstall        Remove autostart
  replicam config           Show settings (vision model, slicer, port)
  replicam status           List jobs
  replicam --version        Version and copyright
  replicam reconstruct <capture-folder> [--room|--turntable] [--preset maximum|high|preview]
                              [--export usdz,obj,stl,ply] [--out <folder>]
                              [--detail preview|reduced|medium|full|raw|custom]
                              [--scale <factor>] [--cut <m>] [--yaw <degrees>]  Refinement (a second run
                              into the same --out folder reuses the checkpoint)
                               Process a capture directly, without an iPhone

\(ProductInfo.copyright) · \(ProductInfo.website)
"""

// Zeilenweise schreiben: Unter launchd geht stdout in eine Datei und wäre sonst blockgepuffert,
// das Log bliebe bis zum Puffer-Überlauf leer.
setvbuf(stdout, nil, _IOLBF, 0)

let config = StationConfig.default

/// STL-Dateien für den Drucker: sichtbar in Dokumente, nicht im versteckten Auftragsspeicher.
let slicerFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Replicam")

/// Einstellungen aus der `config.json`; eine kaputte Datei ist ein Fehler, kein Anlass für Voreinstellungen.
func loadSettings() -> StationSettings {
    do { return try StationSettings.load(from: config.settingsFile) } catch {
        fail("\(config.settingsFile.path): \(error)")
    }
}

/// Öffnet eine Adresse im Standardbrowser.
@Sendable func openInBrowser(_ url: URL) throws {
    try runOpen([url.absoluteString])
}

/// Datenschutzhinweis, wenn Fotos aus „Teil finden“ den Mac verlassen würden.
func printPrivacyNotice(_ settings: StationSettings) async {
    guard let identifier = settings.identifier else { return }
    do {
        guard let destination = try await identifier.externalDestination() else { return }
        print(L("Datenschutz: Das Bildmodell läuft nicht auf diesem Mac. Fotos aus „Teil finden“ gehen an: \(destination). Die App fragt vor jedem Foto nach."))
    } catch {
        print(L("Bildmodell nicht geprüft: \(error.localizedDescription)"))
    }
}

func runOpen(_ arguments: [String]) throws {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = arguments
    try open.run()
    open.waitUntilExit()
    guard open.terminationStatus == 0 else {
        throw StationError.openFailed(open.terminationStatus)
    }
}

let station = StationConfig.hostName
let args = Array(CommandLine.arguments.dropFirst())

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((L("Fehler: \(message)") + "\n").utf8))
    exit(1)
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

let launchAgentLabel = "\(ProductInfo.identifier)-station"
var launchAgentURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
}

func runLaunchctl(_ arguments: [String]) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = arguments
    do { try p.run(); p.waitUntilExit() } catch { fail(L("launchctl: \(error.localizedDescription)")) }
}

switch args.first {
case "pair":
    do {
        let settings = loadSettings()
        let secret = args.contains("--new") ? try config.rotateSecret(station: station)
                                            : try config.loadOrCreateSecret(station: station)
        let host = option("--host") ?? Tailscale.currentDNSName()
        let code = try secret.with(host: host, port: host.map { _ in settings.port })
        print(L("In der Replicam-App: Einstellungen → Mac koppeln → diesen Code scannen.\n"))
        print(TerminalQR.render(code.pairingURL) ?? code.pairingURL)
        print(L("Station: \(code.station)"))
        print(host.map { L("Unterwegs über: \($0):\(settings.port)") } ?? L("Ohne Tailscale: nur im selben WLAN erreichbar."))
    } catch { fail(error.localizedDescription) }

case "serve":
    do {
        let settings = loadSettings()
        let secret = try config.loadOrCreateSecret(station: station)
        let store = try JobStore(root: config.jobs)
        let server = StationServer(stationName: station, store: store, reconstructor: PhotogrammetryReconstructor(),
                                   slicerFolder: slicerFolder, openInSlicer: { try runOpen(["-b", settings.slicerBundleID, $0.path]) },
                                   openURL: openInBrowser, identifier: settings.identifier,
                                   catalog: OllamaModelCatalog(settingsFile: config.settingsFile))
        await server.recover()
        let listener = try StationListener(secret: secret, port: settings.port)
        let port = try await listener.start { conn in Task { await server.serve(conn) } }
        print(L("Replicam-Station „\(station)“ bereit (Port \(port)). Beenden mit Ctrl-C."))
        await printPrivacyNotice(settings)
        // Stündlich ausgelieferte und verwaiste Aufträge entfernen.
        while true {
            try await Task.sleep(for: .seconds(3600))
            store.purge()
        }
    } catch { fail(error.localizedDescription) }

case "install":
    guard let binary = Bundle.main.executableURL?.resolvingSymlinksInPath() else { fail(L("Programmpfad unbekannt")) }
    let logDir = config.base.appendingPathComponent("logs")
    try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
    let plist: [String: Any] = [
        "Label": launchAgentLabel,
        "ProgramArguments": [binary.path, "serve"],
        "RunAtLoad": true,
        "KeepAlive": true,
        // Nicht "Background": das drosselt CPU und I/O für Arbeit, die niemand angefordert hat
        // (launchd.plist(5)). Ein Scan ist angefordert und soll schnell fertig sein.
        "ProcessType": "Standard",
        "StandardOutPath": logDir.appendingPathComponent("station.log").path,
        "StandardErrorPath": logDir.appendingPathComponent("station.log").path,
    ]
    do {
        try FileManager.default.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: launchAgentURL)
    } catch { fail(error.localizedDescription) }
    runLaunchctl(["bootout", "gui/\(getuid())/\(launchAgentLabel)"])
    runLaunchctl(["bootstrap", "gui/\(getuid())", launchAgentURL.path])
    print(L("Autostart eingerichtet: \(launchAgentURL.path)"))
    print(L("Hinweis: Der Programmpfad ist fest eingetragen — nach Verschieben erneut `replicam install`."))

case "config":
    let settings = loadSettings()
    do {
        // Neu geschrieben mit allen Feldern — so sieht man, was sich einstellen lässt.
        try settings.save(to: config.settingsFile)
        print(try String(contentsOf: config.settingsFile, encoding: .utf8))
        print(L("Datei: \(config.settingsFile.path)"))
        await printPrivacyNotice(settings)
        print(L("Nach einer Änderung die Station neu starten (`replicam install`)."))
    } catch { fail(error.localizedDescription) }

case "uninstall":
    runLaunchctl(["bootout", "gui/\(getuid())/\(launchAgentLabel)"])
    try? FileManager.default.removeItem(at: launchAgentURL)
    print(L("Autostart entfernt."))

case "status":
    do {
        let jobs = try JobStore(root: config.jobs).all().sorted { $0.createdAt < $1.createdAt }
        if jobs.isEmpty { print(L("Keine Aufträge.")) }
        for j in jobs {
            print("\(j.id.uuidString.prefix(8))  \(j.plan.kind.rawValue)  \(j.stage.displayName)  \(Int(j.fraction * 100)) %  \(j.failureReason ?? "")")
        }
    } catch { fail(error.localizedDescription) }

case "reconstruct":
    guard args.count >= 2 else { fail(L("Aufnahmeordner fehlt.\n\n\(usage)")) }
    let input = URL(fileURLWithPath: args[1]).standardizedFileURL
    let kind: ScanKind = args.contains("--room") ? .room : args.contains("--turntable") ? .turntable : .object
    let preset = option("--preset").flatMap(QualityPreset.init(rawValue:)) ?? .maximum
    let exports = (option("--export") ?? "usdz").split(separator: ",").compactMap { ExportFormat(rawValue: String($0)) }
    let output = option("--out").map { URL(fileURLWithPath: $0) } ?? input.appendingPathComponent("output")
    let imageCount = (try? FileManager.default.contentsOfDirectory(atPath: input.appendingPathComponent(CaptureLayout.images).path).count) ?? 0
    var plan = ReconstructionPlanner.plan(kind: kind, imageCount: imageCount, tuning: CaptureTuning(),
                                          options: .init(preset: preset, exports: exports))
    if let detail = option("--detail").flatMap(DetailLevel.init(rawValue:)) { plan.detail = detail }
    print(L("Rechne \(imageCount) Bilder als \(kind.displayName), Stufe \(preset.displayName) …"))
    let started = Date()
    do {
        var geometry: ModelAdjustment.Geometry?
        if args.contains(where: { ["--scale", "--cut", "--yaw"].contains($0) }) {
            let previous = output.appendingPathComponent("\(PhotogrammetryReconstructor.modelName).usdz")
            guard FileManager.default.fileExists(atPath: previous.path) else {
                fail(L("Nachbearbeitung braucht einen ersten Lauf in \(output.path)"))
            }
            let box = MDLAsset(url: previous).boundingBox
            let adjustment = ModelAdjustment(scale: option("--scale").flatMap(Double.init) ?? 1,
                                             cutBottom: option("--cut").flatMap(Double.init) ?? 0,
                                             yawDegrees: option("--yaw").flatMap(Double.init) ?? 0)
            geometry = try adjustment.geometry(min: SIMD3<Double>(box.minBounds), max: SIMD3<Double>(box.maxBounds))
        }
        let result = try await PhotogrammetryReconstructor().reconstruct(input: input, output: output, plan: plan, geometry: geometry) { stage, f in
            print("\r\(stage.displayName): \(Int(f * 100)) %   ", terminator: "")
            fflush(stdout)
        }
        print(L("\nFertig nach \(Int(Date().timeIntervalSince(started))) s: \(result.files.joined(separator: ", ")) in \(output.path)"))
        if let d = result.dimensions { print(L("Abmessungen: \(MeasurementFormatting.format(d))")) }
        print(L("Bilder genutzt: \(result.imagesUsed), aussortiert: \(result.imagesDiscarded)"))
        if let t = result.textureSize { print(L("Textur: \(t) × \(t) px")) }
        if let n = result.triangles { print(L("Dreiecke: \(n)")) }
        if let a = result.printAnalysis {
            print(L("Druck-STL: \(a.isWatertight ? L("wasserdicht") : L("NICHT wasserdicht")), \(a.holeCount) Löcher, Volumen \(String(format: "%.1f", a.volume * 1e6)) cm³"))
        }
        if let c = result.coverage {
            print(L("Abdeckung: \(Int(c.coveredFraction() * 100)) %"))
            c.gaps().forEach { print(L("  Lücke: \($0.message)")) }
        }
        result.notes.forEach { print(L("Hinweis: \($0)")) }
    } catch { fail(error.localizedDescription) }

case "--version", "version":
    print(L("Replicam-Station\n\(ProductInfo.copyright) · \(ProductInfo.website)"))

default:
    print(usage)
}
