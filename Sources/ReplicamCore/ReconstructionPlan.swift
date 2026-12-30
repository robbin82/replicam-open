// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Qualitätsstufe aus Nutzersicht. Bewusst nur drei — mehr Auswahl hilft niemandem.
public enum QualityPreset: String, Sendable, Codable, CaseIterable {
    /// Höchste Genauigkeit: Rohgeometrie bzw. eigenes Detailprofil mit 8K/16K-Texturen.
    case maximum
    /// Sehr gut und deutlich schneller.
    case high
    /// Kurze Kontrolle, ob die Aufnahme taugt.
    case preview

    public var displayName: String {
        switch self {
        case .maximum: L("Maximal")
        case .high: L("Hoch")
        case .preview: L("Vorschau")
        }
    }
}

public enum ExportFormat: String, Sendable, Codable, CaseIterable {
    case usdz, obj, stl, ply

    public var displayName: String {
        switch self {
        case .usdz: L("USDZ (Apple, AR)")
        case .obj: L("OBJ + Texturen (Blender, CAD)")
        case .stl: L("STL (3D-Druck)")
        case .ply: L("PLY (Punktwolke/Mesh)")
        }
    }
}

/// Texturkarten für physikalisch korrektes Material (PBR).
public struct TextureMaps: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let diffuse = TextureMaps(rawValue: 1 << 0)
    public static let normal = TextureMaps(rawValue: 1 << 1)
    public static let roughness = TextureMaps(rawValue: 1 << 2)
    public static let ambientOcclusion = TextureMaps(rawValue: 1 << 3)
    public static let displacement = TextureMaps(rawValue: 1 << 4)
    public static let all: TextureMaps = [.diffuse, .normal, .roughness, .ambientOcclusion, .displacement]
}

/// Detailstufe der Apple-Photogrammetrie. Auf dem iPhone gibt es nur `reduced`;
/// alle anderen laufen nur auf dem Mac (laut RealityFoundation-Schnittstelle).
public enum DetailLevel: String, Sendable, Codable {
    case preview, reduced, medium, full, raw, custom
}

/// Vollständige Auftragsbeschreibung, die das iPhone an den Mac schickt.
/// Der Mac führt aus, was hier steht — Entscheidungen fallen in `ReconstructionPlanner`.
public struct ReconstructionPlan: Sendable, Codable, Equatable {
    public var kind: ScanKind
    public var detail: DetailLevel
    /// Nur bei `custom`: Polygonobergrenze.
    public var maxPolygons: Int?
    /// Nur bei `custom`: Texturkantenlänge in Pixeln (1024…16384).
    public var textureSize: Int?
    public var textureMaps: TextureMaps
    public var highFeatureSensitivity: Bool
    /// Objekt vom Hintergrund trennen. Für Räume aus — dort *ist* der Hintergrund das Ziel.
    public var objectMasking: Bool
    /// Bilder sind in Aufnahmereihenfolge — beschleunigt die Zuordnung bei Raumaufnahmen.
    public var sequentialImages: Bool
    /// Begrenzungsbox ignorieren: nötig bei Räumen, sonst schneidet die Rekonstruktion ab.
    public var ignoreBoundingBox: Bool
    /// Vierecke statt Dreiecke — sauberere Topologie zum Weiterbearbeiten.
    public var quadMesh: Bool
    public var exports: [ExportFormat]

    public init(kind: ScanKind, detail: DetailLevel, maxPolygons: Int? = nil, textureSize: Int? = nil,
                textureMaps: TextureMaps, highFeatureSensitivity: Bool, objectMasking: Bool,
                sequentialImages: Bool, ignoreBoundingBox: Bool, quadMesh: Bool, exports: [ExportFormat]) {
        self.kind = kind
        self.detail = detail
        self.maxPolygons = maxPolygons
        self.textureSize = textureSize
        self.textureMaps = textureMaps
        self.highFeatureSensitivity = highFeatureSensitivity
        self.objectMasking = objectMasking
        self.sequentialImages = sequentialImages
        self.ignoreBoundingBox = ignoreBoundingBox
        self.quadMesh = quadMesh
        self.exports = exports
    }
}

public enum ReconstructionPlanner {
    public struct Options: Sendable, Equatable {
        public var preset: QualityPreset
        public var exports: [ExportFormat]
        public var quadMesh: Bool

        public init(preset: QualityPreset = .maximum, exports: [ExportFormat] = [.usdz], quadMesh: Bool = false) {
            self.preset = preset
            self.exports = exports
            self.quadMesh = quadMesh
        }
    }

    public static func plan(kind: ScanKind, imageCount: Int, tuning: CaptureTuning,
                            options: Options) -> ReconstructionPlan {
        var exports = options.exports
        // USDZ ist immer dabei: das ist die Datei, die das iPhone sofort anzeigt.
        if !exports.contains(.usdz) { exports.insert(.usdz, at: 0) }

        let (detail, polygons, texture, maps) = detailProfile(kind: kind, preset: options.preset,
                                                              imageCount: imageCount)
        return ReconstructionPlan(
            kind: kind,
            detail: detail,
            maxPolygons: polygons,
            textureSize: texture,
            textureMaps: maps,
            highFeatureSensitivity: tuning.highFeatureSensitivity,
            objectMasking: kind.isObject,
            // Raum und Drehteller nehmen Bild für Bild der Reihe nach auf.
            sequentialImages: kind.hasFrameFiles,
            ignoreBoundingBox: kind == .room,
            quadMesh: options.quadMesh,
            exports: exports
        )
    }

    /// Objekte bei „Maximal“: `raw` liefert die volle Geometrie, aber ohne verwendbare
    /// Polygonbegrenzung; ein eigenes Profil gibt kontrolliert viele Polygone plus 8K-PBR.
    /// Bei sehr vielen Bildern lohnt 16K, weil genug Bildinformation vorhanden ist.
    static func detailProfile(kind: ScanKind, preset: QualityPreset, imageCount: Int)
        -> (DetailLevel, Int?, Int?, TextureMaps) {
        switch (kind, preset) {
        case (_, .preview):
            return (.preview, nil, nil, [.diffuse])
        case (.object, .high), (.turntable, .high):
            return (.full, nil, nil, .all)
        case (.object, .maximum), (.turntable, .maximum):
            let texture = imageCount >= 150 ? 16384 : 8192
            return (.custom, 3_000_000, texture, .all)
        case (.room, .high):
            return (.medium, nil, nil, [.diffuse, .normal])
        case (.room, .maximum):
            // Räume: Polygone gleichmäßig verteilt, 8K Textur. 16K ergab bei einem 8 × 9 m
            // großen Raum 428 MB — zu viel für Übertragung und Anzeige auf dem iPhone, und
            // an Wänden kaum sichtbar besser (8K ≈ 2 mm pro Pixel auf 250 m² Oberfläche).
            return (.custom, 2_000_000, 8192, [.diffuse, .normal, .ambientOcclusion])
        }
    }
}
