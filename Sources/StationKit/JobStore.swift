// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import ReplicamCore
import os

let stationLog = Logger(subsystem: ProductInfo.identifier, category: "station")

/// Persistenter Zustand eines Auftrags (`job.json` im Auftragsordner).
public struct JobState: Codable, Sendable, Equatable {
    public var id: UUID
    public var plan: ReconstructionPlan
    public var expectedImages: Int
    public var receivedFiles: [String]
    public var stage: JobStage
    public var fraction: Double
    public var createdAt: Date
    public var finishedAt: Date?
    public var report: QualityReport?
    public var outputs: [FileInfo]
    public var failureReason: String?
    public var delivered: Bool
    /// Seit wann das iPhone das Modell hat — ab da läuft die Nachbearbeitungsfrist.
    public var deliveredAt: Date?
    /// Erstes, unbearbeitetes Modell: Nachbearbeitung bezieht sich immer darauf.
    public var originalBoundsMin: [Double]?
    public var originalBoundsMax: [Double]?
    /// Raumausrichtung des ersten Laufs; Nachbearbeitung setzt darauf auf.
    public var alignment: Similarity?
    /// Gewünschte Nachbearbeitung für den nächsten Lauf.
    public var adjustment: ModelAdjustment?

    public init(id: UUID, plan: ReconstructionPlan, expectedImages: Int, now: Date = Date()) {
        self.id = id
        self.plan = plan
        self.expectedImages = expectedImages
        self.receivedFiles = []
        self.stage = .receiving
        self.fraction = 0
        self.createdAt = now
        self.finishedAt = nil
        self.report = nil
        self.outputs = []
        self.failureReason = nil
        self.delivered = false
    }
}

/// Ablage aller Aufträge unter einem Wurzelordner.
/// Layout: `<root>/<uuid>/job.json`, `…/input/…`, `…/output/…`
public struct JobStore: Sendable {
    public let root: URL

    public init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    public func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func input(_ id: UUID) -> URL { folder(id).appendingPathComponent("input", isDirectory: true) }
    public func output(_ id: UUID) -> URL { folder(id).appendingPathComponent("output", isDirectory: true) }
    func stateFile(_ id: UUID) -> URL { folder(id).appendingPathComponent("job.json") }

    public func create(_ state: JobState) throws {
        for dir in [input(state.id), output(state.id)] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try save(state)
    }

    public func save(_ state: JobState) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(state).write(to: stateFile(state.id), options: .atomic)
    }

    public func load(_ id: UUID) throws -> JobState {
        let dec = JSONDecoder()
        return try dec.decode(JobState.self, from: Data(contentsOf: stateFile(id)))
    }

    public func exists(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: stateFile(id).path)
    }

    public func all() -> [JobState] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir in
            guard let id = UUID(uuidString: dir.lastPathComponent) else { return nil }
            do { return try load(id) } catch {
                stationLog.warning("Auftrag \(id, privacy: .public) unlesbar: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
    }

    public func delete(_ id: UUID) throws {
        try FileManager.default.removeItem(at: folder(id))
    }

    /// Entfernt Aufträge gemäß `CleanupPolicy` und liefert die gelöschten IDs.
    @discardableResult
    public func purge(now: Date = Date()) -> [UUID] {
        all().filter {
            CleanupPolicy.stationShouldPurge(jobFinishedAt: $0.finishedAt,
                                             deliveredAt: $0.delivered ? ($0.deliveredAt ?? $0.finishedAt) : nil, now: now)
        }.compactMap { job in
            do { try delete(job.id); return job.id } catch {
                stationLog.warning("Löschen von \(job.id, privacy: .public) fehlgeschlagen: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
    }
}
