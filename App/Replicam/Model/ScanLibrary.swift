// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Observation
import ReplicamCore
import os

let appLog = Logger(subsystem: ProductInfo.identifier, category: "app")

/// Alle Scans auf dem iPhone. Ablage im Dokumentenordner (über die Dateien-App erreichbar):
/// `Scans/<uuid>/scan.json`, `…/capture/` (Aufnahmebilder), `…/model/` (fertiges Modell).
@MainActor
@Observable
final class ScanLibrary {
    private(set) var scans: [ScanRecord] = []
    /// Laufender Fortschritt je Scan (nicht persistent).
    var activity: [UUID: Activity] = [:]

    struct Activity: Equatable {
        var stage: String
        var fraction: Double
    }

    /// LiDAR-Sofortvorschau eines Raums. USDC statt USDZ: ModelIO kann kein USDZ schreiben
    /// (`MDLAsset.canExportFileExtension("usdz")` ist false).
    nonisolated static let previewFileName = "preview.usdc"

    let root: URL

    init(root: URL = URL.documentsDirectory.appendingPathComponent("Scans", isDirectory: true)) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func captureFolder(_ id: UUID) -> URL { folder(id).appendingPathComponent("capture", isDirectory: true) }
    func modelFolder(_ id: UUID) -> URL { folder(id).appendingPathComponent("model", isDirectory: true) }
    private func recordFile(_ id: UUID) -> URL { folder(id).appendingPathComponent("scan.json") }

    func modelURL(_ scan: ScanRecord) -> URL? {
        scan.primaryModel.map { modelFolder(scan.id).appendingPathComponent($0) }
    }

    func modelURL(forID id: UUID) -> URL? {
        scans.first { $0.id == id }.flatMap(modelURL)
    }

    func reload() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        scans = dirs.compactMap { dir in
            let file = dir.appendingPathComponent("scan.json")
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            do { return try JSONDecoder().decode(ScanRecord.self, from: Data(contentsOf: file)) } catch {
                appLog.warning("Scan \(dir.lastPathComponent, privacy: .public) unlesbar: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Legt einen neuen Scan samt Aufnahmeordner an.
    func create(kind: ScanKind) throws -> ScanRecord {
        let record = ScanRecord(name: ScanRecord.defaultName(kind: kind, date: Date()), kind: kind)
        try FileManager.default.createDirectory(at: captureFolder(record.id), withIntermediateDirectories: true)
        try save(record)
        return record
    }

    func save(_ record: ScanRecord) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(record).write(to: recordFile(record.id), options: .atomic)
        if let i = scans.firstIndex(where: { $0.id == record.id }) { scans[i] = record } else {
            scans.insert(record, at: 0)
        }
    }

    func update(_ id: UUID, _ change: (inout ScanRecord) -> Void) {
        guard var record = scans.first(where: { $0.id == id }) else { return }
        change(&record)
        do { try save(record) } catch {
            appLog.error("Speichern von \(id, privacy: .public) fehlgeschlagen: \(error.localizedDescription, privacy: .public)")
        }
    }

    func delete(_ id: UUID) {
        do { try FileManager.default.removeItem(at: folder(id)) } catch {
            appLog.warning("Löschen fehlgeschlagen: \(error.localizedDescription, privacy: .public)")
        }
        scans.removeAll { $0.id == id }
        activity[id] = nil
    }

    /// Entfernt die Aufnahmebilder eines Scans (nach erfolgreicher Berechnung).
    func deleteCapture(_ id: UUID) {
        do {
            try FileManager.default.removeItem(at: captureFolder(id))
            update(id) { $0.imagesDeleted = true }
        } catch {
            appLog.error("Aufnahmebilder nicht gelöscht: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Belegter Speicher eines Ordners in Bytes.
    func size(of url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in e {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
