// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Ordnerstruktur einer Aufnahme — gilt identisch auf iPhone und Mac.
///
/// Objekt: `images/*.heic` direkt aus Apples Object Capture (Tiefe, Schwerkraft und
/// Posen stecken bereits in den HEIC-Metadaten).
///
/// Raum: je Bild drei Dateien mit gleicher Nummer —
/// `images/00042.heic` (Kamerabild), `depth/00042.depth` (LiDAR-Tiefe),
/// `meta/00042.json` (`FrameMeta`: Schwerkraft, Pose).
public enum CaptureLayout {
    public static let images = "images"
    public static let depth = "depth"
    public static let meta = "meta"

    public static func frameName(_ index: Int) -> String { String(format: "%05d", index) }
    public static func imagePath(_ index: Int) -> String { "\(images)/\(frameName(index)).heic" }
    public static func depthPath(_ index: Int) -> String { "\(depth)/\(frameName(index)).depth" }
    public static func metaPath(_ index: Int) -> String { "\(meta)/\(frameName(index)).json" }
    /// Angaben zum ganzen Raum (`RoomInfo`), z. B. die von ARKit erkannte Bodenhöhe.
    public static let roomInfoPath = "\(meta)/room.json"

    /// Alle Dateien eines Aufnahmeordners als relative Pfade, sortiert.
    public static func files(in root: URL) throws -> [String] {
        var out: [String] = []
        for sub in [images, depth, meta] {
            let dir = root.appendingPathComponent(sub)
            guard FileManager.default.fileExists(atPath: dir.path) else { continue }
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
                .filter { !$0.hasPrefix(".") }
            out += names.map { "\(sub)/\($0)" }
        }
        return out.sorted()
    }

    /// Nummern der Bilder im Ordner `images/` (nur Raumformat mit fünfstelligen Namen).
    public static func frameIndices(in root: URL) throws -> [Int] {
        let dir = root.appendingPathComponent(images)
        return try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .compactMap { name -> Int? in
                guard name.hasSuffix(".heic") else { return nil }
                return Int(name.dropLast(5))
            }
            .sorted()
    }
}

/// Angaben zur ganzen Raumaufnahme.
public struct RoomInfo: Codable, Sendable, Equatable {
    /// Höhe des Bodens im ARKit-Weltsystem (Meter), `nil` wenn ARKit keinen Boden erkannt hat.
    public var floorY: Double?

    public init(floorY: Double?) { self.floorY = floorY }
}

/// Raumausrichtung: Die Photogrammetrie rechnet in einem eigenen, beliebig gekippten System
/// ohne echten Maßstab. ARKit kennt für jedes Bild die Kameraposition in Metern mit der
/// Schwerkraft als −y. Aus den Positionspaaren ergibt sich die Abbildung ins ARKit-System;
/// danach Boden auf y = 0 und den Raum über den Ursprung schieben.
public enum RoomAlignment {
    /// Kameraposition aus einer spaltenweise gespeicherten 4×4-Pose.
    public static func cameraPosition(_ meta: FrameMeta) -> SIMD3<Double>? {
        guard meta.transform.count == 16 else { return nil }
        return SIMD3(Double(meta.transform[12]), Double(meta.transform[13]), Double(meta.transform[14]))
    }

    /// Ergebnis mit Restfehler — über 5 % passen die Posen nicht zusammen, dann lieber nicht ausrichten.
    public struct Result: Sendable, Equatable {
        public var transform: Similarity
        /// Restfehler über die Posen, an denen ausgerichtet wurde (`inliers`).
        public var residual: Double
        /// Posen, die zur gefundenen Ausrichtung passen, und alle Posenpaare.
        public var inliers: Int
        public var total: Int
        public var isReliable: Bool { residual < 0.05 }
        /// Mehr als jede zehnte Pose passt nicht: Teile des Raums können im Modell versetzt liegen.
        /// Einzelne Ausreißer (147 von 148) sind kein Grund für eine Warnung.
        public var isPartial: Bool { Double(inliers) < 0.9 * Double(total) }

        public init(transform: Similarity, residual: Double, inliers: Int, total: Int) {
            self.transform = transform
            self.residual = residual
            self.inliers = inliers
            self.total = total
        }
    }

    /// Einstellungen der robusten Suche.
    public struct Robustness: Sendable, Equatable {
        /// Eine Pose passt, wenn sie nach der Ausrichtung höchstens so weit (Meter) von ARKit entfernt liegt.
        public var inlierDistance: Double = 0.25
        /// Mindestanteil passender Posen — darunter wäre es Zufall, dann alle Posen nehmen.
        public var minInlierFraction: Double = 0.3
        public var iterations = 2000
        public static let standard = Robustness()
        public init() {}
    }

    /// Kamerazentren aus Posen. Apple sagt nicht eindeutig, ob eine Pose Kamera→Welt (Zentrum = t)
    /// oder Welt→Kamera (Zentrum = −Rᵀt) ist — beide Lesarten prüfen, die passendere gewinnt.
    public static func alignment(poses: [Int: (rotation: simd_quatd, translation: SIMD3<Double>)],
                                 arkit: [Int: SIMD3<Double>], floorY: Double?,
                                 typicalCameraHeight: Double = 1.3) -> Result? {
        let direct = poses.mapValues(\.translation)
        let inverse = poses.mapValues { -$0.rotation.inverse.act($0.translation) }
        return [direct, inverse]
            .compactMap { alignment(photogrammetry: $0, arkit: arkit, floorY: floorY, typicalCameraHeight: typicalCameraHeight) }
            .max(by: isWorse)
    }

    /// Verlässlich schlägt unverlässlich, dann mehr passende Posen, dann kleinerer Restfehler —
    /// der Restfehler allein zählt nur über die jeweils passenden Posen und ist daher nicht vergleichbar.
    static func isWorse(_ a: Result, than b: Result) -> Bool {
        if a.isReliable != b.isReliable { return !a.isReliable }
        if a.inliers != b.inliers { return a.inliers < b.inliers }
        return a.residual > b.residual
    }

    /// `photogrammetry` und `arkit` sind Kamerapositionen je Bildnummer.
    /// Ohne erkannten Boden dient der tiefste Punkt der Kamerabahn minus `typicalCameraHeight` —
    /// grob, aber besser als ein schwebender oder versunkener Raum.
    ///
    /// **Robust:** Apples Photogrammetrie zerlegt schwierige Räume in Teilstücke
    /// mit je eigenem Maßstab — beim Raumscan drei Stück (35, 17 und 6 Posen). Über
    /// alle Posen gerechnet lag der Restfehler bei 0,99, das größte Teilstück allein passt mit 0,049.
    /// Deshalb: größte Teilmenge suchen, die zu *einer* Ausrichtung passt (RANSAC, fester Startwert →
    /// reproduzierbar), und daran ausrichten.
    public static func alignment(photogrammetry: [Int: SIMD3<Double>], arkit: [Int: SIMD3<Double>],
                                 floorY: Double?, typicalCameraHeight: Double = 1.3,
                                 robustness: Robustness = .standard) -> Result? {
        let ids = photogrammetry.keys.filter { arkit[$0] != nil }.sorted()
        let source = ids.map { photogrammetry[$0]! }, target = ids.map { arkit[$0]! }
        guard let all = Similarity.estimate(from: source, to: target) else { return nil }
        let found = largestConsistentSubset(source: source, target: target, robustness: robustness)
        let chosen = found ?? Array(source.indices)
        let src = chosen.map { source[$0] }, dst = chosen.map { target[$0] }
        let toWorld = chosen.count == source.count ? all : (Similarity.estimate(from: src, to: dst) ?? all)
        // Raummitte und Boden aus der ganzen ARKit-Bahn: Die ist auch dort richtig, wo die Photogrammetrie zerfiel.
        let center = target.reduce(.zero, +) / Double(target.count)
        let floor = floorY ?? ((target.map(\.y).min() ?? 0) - typicalCameraHeight)
        return Result(transform: toWorld.then(Similarity(translation: SIMD3(-center.x, -floor, -center.z))),
                      residual: toWorld.relativeResidual(from: src, to: dst),
                      // Ohne stimmige Teilmenge passt keine Pose — nicht „alle“ melden (Raumscan 2).
                      inliers: found?.count ?? 0, total: source.count)
    }

    /// Indizes der größten Teilmenge, die zu einer Ähnlichkeitstransformation passt;
    /// `nil`, wenn keine ausreichend große existiert.
    static func largestConsistentSubset(source: [SIMD3<Double>], target: [SIMD3<Double>],
                                        robustness: Robustness) -> [Int]? {
        let n = source.count
        guard n >= 3 else { return nil }
        let needed = max(3, Int((Double(n) * robustness.minInlierFraction).rounded(.up)))
        func inliers(of t: Similarity) -> [Int] {
            source.indices.filter { simd_distance(t.apply(source[$0]), target[$0]) <= robustness.inlierDistance }
        }
        var rng = SplitMix64(seed: 0x5245504C)  // „REPL“
        var best: [Int] = []
        for _ in 0..<robustness.iterations {
            let a = rng.next(below: n), b = rng.next(below: n), c = rng.next(below: n)
            guard a != b, b != c, a != c,
                  let t = Similarity.estimate(from: [source[a], source[b], source[c]],
                                              to: [target[a], target[b], target[c]]),
                  t.scale > 1e-3, t.scale < 1e3 else { continue }
            let found = inliers(of: t)
            if found.count > best.count { best = found }
            if best.count == n { break }
        }
        guard best.count >= needed else { return nil }
        // Einmal an allen gefundenen Posen nachschärfen, dann die passenden neu bestimmen.
        if let refined = Similarity.estimate(from: best.map { source[$0] }, to: best.map { target[$0] }) {
            let again = inliers(of: refined)
            if again.count >= best.count { best = again }
        }
        return best
    }
}

/// Kleiner, reproduzierbarer Zufallsgenerator (SplitMix64) — gleiche Eingabe, gleiche Ausrichtung.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func next(below n: Int) -> Int { Int(next() % UInt64(n)) }
}

/// Zusatzdaten je Raumbild.
public struct FrameMeta: Codable, Sendable, Equatable {
    /// Schwerkraftvektor im Kamerasystem (in g). Hilft der Photogrammetrie, „oben“ zu kennen.
    public var gravity: [Double]
    /// Kamerapose (4×4, spaltenweise) im ARKit-Weltsystem.
    public var transform: [Float]
    /// Brennweite und Hauptpunkt in Pixeln des gespeicherten Bildes.
    public var intrinsics: [Float]
    public var imageWidth: Int
    public var imageHeight: Int
    public var timestamp: Double

    public init(gravity: [Double], transform: [Float], intrinsics: [Float],
                imageWidth: Int, imageHeight: Int, timestamp: Double) {
        self.gravity = gravity
        self.transform = transform
        self.intrinsics = intrinsics
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.timestamp = timestamp
    }

    /// Schwerkraft so, wie die Photogrammetrie sie erwartet: im Gerätesystem von CoreMotion
    /// (x rechts, y zum oberen Rand, z aus dem Display). Gespeichert ist sie im ARKit-Kamerasystem,
    /// das um 90° um z dagegen gedreht ist (Kamera-x = Geräte-−y, Kamera-y = Geräte-x).
    /// `nil`, wenn keine Schwerkraft aufgezeichnet ist (Drehteller).
    public var deviceGravity: SIMD3<Double>? {
        guard gravity.count == 3 else { return nil }
        return SIMD3(gravity[1], -gravity[0], gravity[2])
    }
}

/// Tiefenkarte als Datei: 8 Byte Kopf (`DPT1`, UInt16 Breite, UInt16 Höhe, little endian)
/// gefolgt von Float32-Metern zeilenweise. Bewusst simpel — kein Bildformat verfälscht Werte.
public struct DepthMap: Sendable, Equatable {
    public static let magic = Data("DPT1".utf8)

    public let width: Int
    public let height: Int
    public let meters: [Float]

    public init(width: Int, height: Int, meters: [Float]) {
        precondition(meters.count == width * height, "Tiefenwerte passen nicht zur Größe")
        self.width = width
        self.height = height
        self.meters = meters
    }

    public func encoded() -> Data {
        var d = Self.magic
        var w = UInt16(width).littleEndian, h = UInt16(height).littleEndian
        withUnsafeBytes(of: &w) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: &h) { d.append(contentsOf: $0) }
        meters.withUnsafeBufferPointer { buf in
            for v in buf {
                var bits = v.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { d.append(contentsOf: $0) }
            }
        }
        return d
    }

    public enum DecodeError: Error, Equatable { case badMagic, truncated }

    public static func decode(_ data: Data) throws -> DepthMap {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, Data(bytes[0..<4]) == magic else { throw DecodeError.badMagic }
        let w = Int(UInt16(bytes[4]) | UInt16(bytes[5]) << 8)
        let h = Int(UInt16(bytes[6]) | UInt16(bytes[7]) << 8)
        guard bytes.count == 8 + w * h * 4 else { throw DecodeError.truncated }
        var meters = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let o = 8 + i * 4
            let bits = UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24
            meters[i] = Float(bitPattern: bits)
        }
        return DepthMap(width: w, height: h, meters: meters)
    }
}
