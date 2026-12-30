// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Version des Übertragungsprotokolls zwischen iPhone und Mac.
/// Erhöhen, sobald sich eine Nachricht inkompatibel ändert.
public let scanProtocolVersion = 3

public struct FileInfo: Sendable, Codable, Equatable {
    public var name: String
    public var size: Int64
    /// SHA-256 als Hex.
    public var sha256: String

    public init(name: String, size: Int64, sha256: String) {
        self.name = name
        self.size = size
        self.sha256 = sha256
    }
}

/// Abmessungen des Modells in Metern (achsenparallele Box).
public struct Dimensions: Sendable, Codable, Equatable {
    public var width: Double
    public var height: Double
    public var depth: Double

    public init(width: Double, height: Double, depth: Double) {
        self.width = width
        self.height = height
        self.depth = depth
    }
}

/// Bericht zu einem fertigen Modell — wird im iPhone beim Modell gespeichert.
public struct QualityReport: Sendable, Codable, Equatable {
    public var imagesReceived: Int
    public var imagesUsed: Int
    public var imagesDiscardedBlurry: Int
    public var detail: DetailLevel
    /// Tatsächliche Texturkantenlänge im Modell (gemessen, nicht angefordert).
    public var textureSize: Int?
    /// Dreiecke im Modell.
    public var triangles: Int?
    public var dimensions: Dimensions?
    public var processingSeconds: Double
    public var station: String
    public var notes: [String]
    /// Box des Modells (Meter) — Grundlage für Zuschnitt und Ausrichtung beim Nachbearbeiten.
    public var boundsMin: [Double]?
    public var boundsMax: [Double]?
    /// Angewandte Nachbearbeitung, `nil` = Originalmodell.
    public var adjustment: ModelAdjustment?
    /// Prüfung des druckfertigen STL (Wasserdichtheit, Löcher, Volumen).
    public var printAnalysis: PrintAnalysis?
    /// Welche Richtungen die Fotos abdecken — zeigt, wo beim nächsten Mal Bilder fehlen.
    public var coverage: CoverageMap?

    public init(imagesReceived: Int, imagesUsed: Int, imagesDiscardedBlurry: Int, detail: DetailLevel,
                textureSize: Int?, triangles: Int? = nil, dimensions: Dimensions?, processingSeconds: Double,
                station: String, notes: [String]) {
        self.imagesReceived = imagesReceived
        self.imagesUsed = imagesUsed
        self.imagesDiscardedBlurry = imagesDiscardedBlurry
        self.detail = detail
        self.textureSize = textureSize
        self.triangles = triangles
        self.dimensions = dimensions
        self.processingSeconds = processingSeconds
        self.station = station
        self.notes = notes
    }
}

public enum JobStage: String, Sendable, Codable {
    case receiving, queued, filtering, reconstructing, exporting, finished, failed

    public var displayName: String {
        switch self {
        case .receiving: L("Bilder werden übertragen")
        case .queued: L("Wartet auf den Mac")
        case .filtering: L("Bilder werden geprüft")
        case .reconstructing: L("Modell wird berechnet")
        case .exporting: L("Dateien werden erzeugt")
        case .finished: L("Fertig")
        case .failed: L("Fehlgeschlagen")
        }
    }
}

/// Alle Nachrichten zwischen iPhone (Client) und Mac (Station).
public enum ScanMessage: Sendable, Codable, Equatable {
    // Verbindungsaufbau
    case hello(protocolVersion: Int, device: String)
    case welcome(protocolVersion: Int, station: String)
    // Auftrag anlegen und Bilder hochladen
    case createJob(jobID: UUID, plan: ReconstructionPlan, imageCount: Int)
    case fileBegin(jobID: UUID, file: FileInfo)
    /// Nutzdaten hängen als Binärteil am Frame.
    case fileChunk(jobID: UUID, name: String, offset: Int64)
    case fileEnd(jobID: UUID, name: String)
    case startJob(jobID: UUID)
    // Fortschritt und Ergebnis
    case queryJob(jobID: UUID)
    case progress(jobID: UUID, stage: JobStage, fraction: Double)
    case jobFinished(jobID: UUID, report: QualityReport, files: [FileInfo])
    case jobFailed(jobID: UUID, reason: String)
    /// `offset`: ab hier weiterladen (abgebrochener Download). Fehlt bei älteren Apps → 0.
    case fetchResult(jobID: UUID, name: String, offset: Int64? = nil)
    /// iPhone hat alles geprüft und gespeichert — der Mac darf aufräumen.
    case ackDelivered(jobID: UUID)
    /// Modell mit Maßstab/Zuschnitt/Drehung neu rechnen — solange der Mac die Bilder noch hat.
    case refineJob(jobID: UUID, adjustment: ModelAdjustment)
    /// Nutzer schließt den Scan ab: Rohdaten auf dem Mac sofort löschen.
    case releaseJob(jobID: UUID)
    /// Druck-STL auf dem Mac im Slicer öffnen; `name` ist der Scan-Name für die Datei.
    case openInSlicer(jobID: UUID, name: String)
    /// Antwort darauf: so heißt die Datei im Replicam-Ordner des Macs.
    case slicerOpened(jobID: UUID, file: String)
    /// Teilesuche im Browser des Macs öffnen — dort führt „In Bambu Studio öffnen“ direkt in den
    /// Slicer. Die Adresse baut die Station selbst aus Seite und Suchbegriff.
    case openSearch(site: PartSearch.Site, query: String)
    case searchOpened
    /// Foto (JPEG als Binärteil) vom Bildmodell auswerten lassen: Objekt oder Teilenummer.
    /// Würde das Foto den Mac verlassen, sendet die Station es nur, wenn `acceptedDestination` genau dieses
    /// Ziel nennt — eine Zustimmung gilt nicht für ein später gewähltes Modell.
    case identifyPart(acceptedDestination: String?)
    /// Rückfrage statt Ergebnis: Das Modell läuft nicht auf dem Mac, das Foto ginge an `destination`.
    case externalModel(destination: String)
    case partIdentified(PartIdentification)
    /// Bildmodelle auflisten bzw. eines wählen (leer = aus); Antwort ist beide Male `visionModels`.
    case queryVisionModels
    case selectVisionModel(name: String)
    case visionModels(models: [VisionModel], selected: String)
    case error(String)
}

/// Ein Frame: Kopf (JSON) + optionaler Binärteil.
/// Format: [UInt32 BE Kopflänge][UInt32 BE Nutzlänge][Kopf][Nutzdaten]
public struct Frame: Sendable, Equatable {
    public var message: ScanMessage
    public var payload: Data

    public init(_ message: ScanMessage, payload: Data = Data()) {
        self.message = message
        self.payload = payload
    }
}

public enum FrameError: Error, Equatable {
    case headerTooLarge(Int)
    case payloadTooLarge(Int)
    case malformedHeader(String)
}

public enum FrameCodec {
    public static let maxHeaderBytes = 256 * 1024
    /// Dateien gehen in Stücken über die Leitung — so bleibt der Speicher klein,
    /// auch wenn ein Modell mit 16K-Texturen mehrere hundert MB hat.
    public static let chunkBytes = 1 * 1024 * 1024
    public static let maxPayloadBytes = 4 * 1024 * 1024

    public static func encode(_ frame: Frame) throws -> Data {
        let header = try JSONEncoder().encode(frame.message)
        guard header.count <= maxHeaderBytes else { throw FrameError.headerTooLarge(header.count) }
        guard frame.payload.count <= maxPayloadBytes else { throw FrameError.payloadTooLarge(frame.payload.count) }
        var out = Data(capacity: 8 + header.count + frame.payload.count)
        out.append(bigEndian: UInt32(header.count))
        out.append(bigEndian: UInt32(frame.payload.count))
        out.append(header)
        out.append(frame.payload)
        return out
    }
}

/// Setzt Frames aus beliebig zerstückelten Netzwerkdaten zusammen.
public struct FrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    /// Hängt Daten an und liefert alle vollständigen Frames.
    /// Wirft bei Größenverletzung — die Verbindung ist dann zu schließen.
    public mutating func feed(_ data: Data) throws -> [Frame] {
        buffer.append(data)
        var frames: [Frame] = []
        while buffer.count >= 8 {
            let start = buffer.startIndex
            let headerLen = Int(buffer.readUInt32(at: start))
            let payloadLen = Int(buffer.readUInt32(at: start + 4))
            guard headerLen <= FrameCodec.maxHeaderBytes else { throw FrameError.headerTooLarge(headerLen) }
            guard payloadLen <= FrameCodec.maxPayloadBytes else { throw FrameError.payloadTooLarge(payloadLen) }
            let total = 8 + headerLen + payloadLen
            guard buffer.count >= total else { break }
            let headerData = buffer.subdata(in: (start + 8)..<(start + 8 + headerLen))
            let payload = buffer.subdata(in: (start + 8 + headerLen)..<(start + total))
            let message: ScanMessage
            do {
                message = try JSONDecoder().decode(ScanMessage.self, from: headerData)
            } catch {
                throw FrameError.malformedHeader(String(describing: error))
            }
            frames.append(Frame(message, payload: payload))
            buffer.removeSubrange(start..<(start + total))
        }
        return frames
    }

    public var bufferedBytes: Int { buffer.count }
}

extension Data {
    mutating func append(bigEndian value: UInt32) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    func readUInt32(at index: Index) -> UInt32 {
        self[index..<(index + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
    }
}
