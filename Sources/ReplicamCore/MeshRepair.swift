// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Dreiecksnetz für den 3D-Druck. Koordinaten in Metern (wie aus der Rekonstruktion),
/// Dreiecke gegen den Uhrzeigersinn von außen gesehen (Normale zeigt nach außen).
///
/// Alle Operationen sind rein und liefern ein neues Netz. Laufzeit linear in der Netzgröße
/// (Wörterbücher über Kanten-/Rasterschlüssel) — ausgelegt auf einige Millionen Dreiecke.
/// Voraussetzung: Alle Indizes zeigen auf vorhandene Positionen (`hasValidIndices`).
public struct TriangleMesh: Sendable, Equatable {
    public var positions: [SIMD3<Float>]
    public var triangles: [SIMD3<UInt32>]

    public init(positions: [SIMD3<Float>] = [], triangles: [SIMD3<UInt32>] = []) {
        self.positions = positions
        self.triangles = triangles
    }

    /// Ergebnis der Randsuche: geschlossene Randschleifen (= Löcher) und Ketten, die nicht schließen.
    public struct BoundaryScan: Sendable, Equatable {
        /// Geordnete Schleifen; aufeinanderfolgende Indizes bilden je eine Randkante a→b.
        public var loops: [[UInt32]]
        /// Randketten, die nicht zum Anfang zurückfinden (meist falsch orientierte Dreiecke).
        /// Werden nicht gefüllt — ein Fächer über eine offene Kette würde Unsinn erzeugen.
        public var openChains: Int
    }

    /// Alle Indizes gültig? Ungültige Indizes sind ein Programmfehler beim Einlesen; die
    /// übrigen Funktionen würden daran abstürzen statt still Unsinn zu liefern.
    public var hasValidIndices: Bool {
        let n = UInt32(clamping: positions.count)
        return triangles.allSatisfy { $0.x < n && $0.y < n && $0.z < n }
    }

    // MARK: - Schweißen

    /// Führt Positionen zusammen, die in dieselbe Rasterzelle der Kantenlänge `tolerance` fallen,
    /// und entfernt entartete Dreiecke (doppelter Index, Fläche ≈ 0, nicht endliche Koordinaten).
    ///
    /// Photogrammetrie-Netze haben an UV-Nähten doppelte Vertices — ohne Schweißen sieht jede
    /// Naht wie ein Loch aus. Unbenutzte Vertices fallen dabei weg.
    /// Grenze: Zwei Punkte knapp beiderseits einer Zellgrenze werden nicht vereint; für exakte
    /// Duplikate (der Normalfall an Nähten) spielt das keine Rolle.
    public func welded(tolerance: Float = 1e-6) -> TriangleMesh {
        precondition(tolerance > 0 && tolerance.isFinite, "Toleranz muss positiv sein")
        struct Cell: Hashable { let x, y, z: Int64 }
        // Jenseits davon passt die Rasterkoordinate nicht mehr sicher in Int64.
        let limit: Float = 9e18

        var cellIndex: [Cell: UInt32] = [:]
        cellIndex.reserveCapacity(positions.count)
        var remap = [UInt32](repeating: .max, count: positions.count)
        var out = TriangleMesh()
        out.positions.reserveCapacity(positions.count)
        out.triangles.reserveCapacity(triangles.count)

        func cell(_ p: SIMD3<Float>) -> Cell? {
            let q = (p / tolerance).rounded(.toNearestOrAwayFromZero)
            guard q.x.isFinite, q.y.isFinite, q.z.isFinite,
                  abs(q.x) < limit, abs(q.y) < limit, abs(q.z) < limit else { return nil }
            return Cell(x: Int64(q.x), y: Int64(q.y), z: Int64(q.z))
        }

        func index(_ v: UInt32) -> UInt32? {
            if remap[Int(v)] != .max { return remap[Int(v)] }
            let p = positions[Int(v)]
            guard let c = cell(p) else { return nil }
            if let existing = cellIndex[c] {
                remap[Int(v)] = existing
                return existing
            }
            let new = UInt32(out.positions.count)
            out.positions.append(p)
            cellIndex[c] = new
            remap[Int(v)] = new
            return new
        }

        let minDoubleArea = tolerance * tolerance
        for t in triangles {
            guard let a = index(t.x), let b = index(t.y), let c = index(t.z),
                  a != b, b != c, a != c else { continue }
            let pa = out.positions[Int(a)], pb = out.positions[Int(b)], pc = out.positions[Int(c)]
            guard length(cross(pb - pa, pc - pa)) > minDoubleArea else { continue }
            out.triangles.append(SIMD3(a, b, c))
        }
        // Vertices, die nur in verworfenen Dreiecken vorkamen, wieder entfernen.
        return out.compacted()
    }

    // MARK: - Ränder und Löcher

    /// Geordnete Randschleifen. Randkante a→b: kommt in einem Dreieck vor, b→a in keinem.
    public func boundaryLoops() -> [[UInt32]] {
        boundaryScan().loops
    }

    public func boundaryScan() -> BoundaryScan {
        var directed = Set<UInt64>(minimumCapacity: triangles.count * 3)
        for t in triangles {
            for (a, b) in Self.edges(t) { directed.insert(Self.key(a, b)) }
        }

        var next: [UInt32: [UInt32]] = [:]
        var incoming: [UInt32: Int] = [:]
        var seen = Set<UInt64>()
        var order: [UInt32] = []
        for t in triangles {
            for (a, b) in Self.edges(t) where !directed.contains(Self.key(b, a)) {
                guard seen.insert(Self.key(a, b)).inserted else { continue }
                next[a, default: []].append(b)
                incoming[b, default: 0] += 1
                order.append(a)
            }
        }

        // Kettenanfänge (ohne eingehende Randkante) zuerst, damit eine offene Kette
        // als eine gezählt wird und nicht in Bruchstücken.
        let starts = order.filter { incoming[$0] == nil } + order.filter { incoming[$0] != nil }

        var scan = BoundaryScan(loops: [], openChains: 0)
        for start in starts {
            guard let first = next[start]?.popLast() else { continue }
            var loop = [start]
            var current = first
            // Jeder Schritt verbraucht eine Kante — die Schleife endet sicher.
            while current != start {
                loop.append(current)
                guard let n = next[current]?.popLast() else { break }
                current = n
            }
            if current == start && loop.count >= 3 {
                scan.loops.append(loop)
            } else {
                scan.openChains += 1
            }
        }
        return scan
    }

    /// Schließt jede Randschleife mit einem Fächer um ihren Schwerpunkt (neuer Vertex).
    /// Die neuen Dreiecke benutzen jede Randkante in Gegenrichtung — so bleibt das Netz
    /// konsistent orientiert. Offene Ketten bleiben offen (siehe `BoundaryScan.openChains`).
    ///
    /// Grenze: Für stark gewölbte oder verschlungene Löcher kann der Fächer sich selbst
    /// durchdringen. Bei typischen Scan-Löchern (klein, annähernd eben) reicht er.
    public func filledHoles() -> TriangleMesh {
        filling(boundaryLoops())
    }

    func filling(_ loops: [[UInt32]]) -> TriangleMesh {
        var out = self
        for loop in loops where loop.count >= 3 {
            if loop.count == 3 {
                out.triangles.append(SIMD3(loop[2], loop[1], loop[0]))
                continue
            }
            var sum = SIMD3<Double>.zero
            for v in loop { sum += SIMD3<Double>(positions[Int(v)]) }
            let center = UInt32(out.positions.count)
            out.positions.append(SIMD3<Float>(sum / Double(loop.count)))
            for i in loop.indices {
                let a = loop[i], b = loop[(i + 1) % loop.count]
                out.triangles.append(SIMD3(b, a, center))
            }
        }
        return out
    }

    // MARK: - Ebener Schnitt

    /// Entfernt alles unterhalb der Ebene y und schließt die Schnittöffnung — ergibt eine plane
    /// Standfläche. Dreiecke, die die Ebene kreuzen, werden geteilt; ein Schnittpunkt auf einer
    /// Kante wird nur einmal angelegt, damit beide Nachbardreiecke ihn teilen.
    /// Punkte genau auf der Ebene zählen als „oben“ und werden selbst als Schnittpunkt genutzt.
    ///
    /// Voraussetzung: geschweißtes Netz (sonst teilen Nachbarn keine Kanten). Gefüllt werden nur
    /// Randschleifen, die vollständig in der Ebene liegen; andere Löcher bleiben unberührt.
    /// Grenze: Der Deckel ist ein Fächer um den Schwerpunkt. Bei nicht sternförmigen Querschnitten
    /// (z. B. U-Form) überlappen sich Deckeldreiecke; Volumen und Wasserdichtheit stimmen trotzdem.
    /// Ringförmige Querschnitte (Rohr) bekommen zwei übereinanderliegende Deckel statt eines Rings.
    public func cut(belowY y: Float) -> TriangleMesh {
        var out = TriangleMesh(positions: positions, triangles: [])
        out.triangles.reserveCapacity(triangles.count)
        var crossing: [UInt64: UInt32] = [:]

        func isAbove(_ v: UInt32) -> Bool { positions[Int(v)].y >= y }

        // a liegt oben, b unten.
        func split(_ a: UInt32, _ b: UInt32) -> UInt32 {
            if positions[Int(a)].y == y { return a }
            let key = Self.undirectedKey(a, b)
            if let existing = crossing[key] { return existing }
            // Immer vom kleineren Index aus rechnen — dieselbe Kante ergibt bitgleich denselben Punkt.
            let (lo, hi) = a < b ? (a, b) : (b, a)
            let p = positions[Int(lo)], q = positions[Int(hi)]
            let t = (y - p.y) / (q.y - p.y)
            var point = p + (q - p) * t
            point.y = y
            let index = UInt32(out.positions.count)
            out.positions.append(point)
            crossing[key] = index
            return index
        }

        func emit(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
            guard a != b, b != c, a != c else { return }
            out.triangles.append(SIMD3(a, b, c))
        }

        for t in triangles {
            let v = [t.x, t.y, t.z]
            let above = v.map(isAbove)
            switch above.filter({ $0 }).count {
            case 3:
                out.triangles.append(t)
            case 1:
                // Drehen, sodass der obere Vertex vorn steht — Reihenfolge (Windung) bleibt.
                let k = above.firstIndex(of: true)!
                let a = v[k], b = v[(k + 1) % 3], c = v[(k + 2) % 3]
                emit(a, split(a, b), split(a, c))
            case 2:
                let k = above.firstIndex(of: false)!
                let c = v[k], a = v[(k + 1) % 3], b = v[(k + 2) % 3]
                let bc = split(b, c), ac = split(a, c)
                emit(a, b, bc)
                emit(a, bc, ac)
            default:
                continue
            }
        }

        let trimmed = out.compacted()
        let caps = trimmed.boundaryLoops().filter { loop in
            loop.allSatisfy { trimmed.positions[Int($0)].y == y }
        }
        return trimmed.filling(caps)
    }

    /// Druckfertig machen: schweißen → Löcher schließen → optional plan abschneiden.
    ///
    /// Löcher werden VOR dem Schnitt geschlossen: Kreuzt ein Loch die Schnittebene, verschmölze es
    /// sonst mit der Schnittöffnung zu einer nicht ebenen Schleife, und der Deckel-Fächer läge
    /// schief im Objekt. Der Schnitt erzeugt danach nur ebene Deckel und schließt sie selbst.
    public func printReady(cutHeight: Float?) -> TriangleMesh {
        let mesh = welded().filledHoles()
        guard let cutHeight else { return mesh }
        return mesh.cut(belowY: cutHeight)
    }

    // MARK: - Analyse

    public func analysis() -> PrintAnalysis {
        struct Use { var count = 0; var forward = 0 }
        var edges: [UInt64: Use] = [:]
        edges.reserveCapacity(triangles.count * 3 / 2 + 1)
        var volume = 0.0
        for t in triangles {
            for (a, b) in Self.edges(t) {
                edges[Self.undirectedKey(a, b), default: Use()].count += 1
                if a < b { edges[Self.undirectedKey(a, b)]!.forward += 1 }
            }
            let a = SIMD3<Double>(positions[Int(t.x)])
            let b = SIMD3<Double>(positions[Int(t.y)])
            let c = SIMD3<Double>(positions[Int(t.z)])
            volume += dot(a, cross(b, c)) / 6
        }

        var boundary = 0, nonManifold = 0, flipped = 0
        for use in edges.values {
            switch use.count {
            case 1: boundary += 1
            case 2 where use.forward != 1: flipped += 1
            case 3...: nonManifold += 1
            default: break
            }
        }

        var lo = SIMD3<Float>.zero, hi = SIMD3<Float>.zero
        if let first = positions.first {
            lo = first; hi = first
            for p in positions {
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
            }
        }

        let scan = boundaryScan()
        return PrintAnalysis(
            triangleCount: triangles.count,
            holeCount: scan.loops.count,
            openBoundaryChains: scan.openChains,
            boundaryEdgeCount: boundary,
            nonManifoldEdgeCount: nonManifold,
            flippedEdgeCount: flipped,
            isWatertight: !triangles.isEmpty && boundary == 0 && nonManifold == 0,
            volume: abs(volume),
            boundsMin: lo,
            boundsMax: hi
        )
    }

    // MARK: - STL

    /// Binäres STL, little endian. `scale` rechnet die Einheit um — Slicer erwarten
    /// Millimeter, aus Metern also 1000.
    /// Der Kopf beginnt bewusst nicht mit „solid“: Manche Programme halten die Datei sonst für ASCII-STL.
    public func stlBinary(scale: Float = 1) -> Data {
        precondition(scale > 0 && scale.isFinite, "Maßstab muss positiv sein")
        precondition(triangles.count <= Int(UInt32.max), "Zu viele Dreiecke für STL")
        var bytes: [UInt8] = []
        bytes.reserveCapacity(84 + 50 * triangles.count)

        var header = Array("Replicam binary STL".utf8)
        header += [UInt8](repeating: 0x20, count: 80 - header.count)
        bytes += header
        Self.append(UInt32(triangles.count), to: &bytes)

        for t in triangles {
            let a = positions[Int(t.x)], b = positions[Int(t.y)], c = positions[Int(t.z)]
            let n = cross(b - a, c - a)
            let len = length(n)
            // Winzige Dreiecke: Nullnormale ist erlaubt, Slicer berechnen sie dann selbst.
            let normal = len > 0 && len.isFinite ? n / len : .zero
            for vector in [normal, a * scale, b * scale, c * scale] {
                Self.append(vector.x.bitPattern, to: &bytes)
                Self.append(vector.y.bitPattern, to: &bytes)
                Self.append(vector.z.bitPattern, to: &bytes)
            }
            bytes += [0, 0]
        }
        return Data(bytes)
    }

    // MARK: - Hilfen

    /// Entfernt Positionen, auf die kein Dreieck zeigt; Reihenfolge der übrigen bleibt.
    func compacted() -> TriangleMesh {
        var remap = [UInt32](repeating: .max, count: positions.count)
        var out = TriangleMesh()
        out.triangles.reserveCapacity(triangles.count)
        func index(_ v: UInt32) -> UInt32 {
            if remap[Int(v)] == .max {
                remap[Int(v)] = UInt32(out.positions.count)
                out.positions.append(positions[Int(v)])
            }
            return remap[Int(v)]
        }
        for t in triangles {
            out.triangles.append(SIMD3(index(t.x), index(t.y), index(t.z)))
        }
        return out
    }

    static func edges(_ t: SIMD3<UInt32>) -> [(UInt32, UInt32)] {
        [(t.x, t.y), (t.y, t.z), (t.z, t.x)]
    }

    static func key(_ a: UInt32, _ b: UInt32) -> UInt64 {
        UInt64(a) << 32 | UInt64(b)
    }

    static func undirectedKey(_ a: UInt32, _ b: UInt32) -> UInt64 {
        a < b ? key(a, b) : key(b, a)
    }

    static func append(_ value: UInt32, to bytes: inout [UInt8]) {
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }
}

/// Druckbarkeit auf einen Blick — für Anzeige und Protokoll.
public struct PrintAnalysis: Sendable, Equatable, Codable {
    public var triangleCount: Int
    /// Geschlossene Randschleifen = Löcher.
    public var holeCount: Int
    /// Randketten, die nicht schließen — werden von `filledHoles` nicht repariert.
    public var openBoundaryChains: Int
    /// Kanten, die nur zu einem Dreieck gehören.
    public var boundaryEdgeCount: Int
    /// Kanten, die zu mehr als zwei Dreiecken gehören.
    public var nonManifoldEdgeCount: Int
    /// Kanten zweier Dreiecke mit widersprüchlicher Windung. Zählt nicht gegen `isWatertight`
    /// (das Netz ist dann geschlossen), verfälscht aber das Volumen und die Innen/Außen-Erkennung.
    public var flippedEdgeCount: Int
    /// Keine Rand- und keine nicht-mannigfaltigen Kanten.
    public var isWatertight: Bool
    /// Betrag des Volumens nach dem Divergenzsatz, in Netzeinheiten³. Nur bei wasserdichtem,
    /// konsistent orientiertem Netz aussagekräftig.
    public var volume: Double
    /// Begrenzungsquader; bei leerem Netz beide null.
    public var boundsMin: SIMD3<Float>
    public var boundsMax: SIMD3<Float>

    public init(triangleCount: Int, holeCount: Int, openBoundaryChains: Int, boundaryEdgeCount: Int,
                nonManifoldEdgeCount: Int, flippedEdgeCount: Int, isWatertight: Bool, volume: Double,
                boundsMin: SIMD3<Float>, boundsMax: SIMD3<Float>) {
        self.triangleCount = triangleCount
        self.holeCount = holeCount
        self.openBoundaryChains = openBoundaryChains
        self.boundaryEdgeCount = boundaryEdgeCount
        self.nonManifoldEdgeCount = nonManifoldEdgeCount
        self.flippedEdgeCount = flippedEdgeCount
        self.isWatertight = isWatertight
        self.volume = volume
        self.boundsMin = boundsMin
        self.boundsMax = boundsMax
    }
}
