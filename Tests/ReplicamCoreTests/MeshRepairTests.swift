// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ReplicamCore

@Suite("Netzreparatur für den 3D-Druck")
struct MeshRepairTests {
    /// Einheitswürfel 0…1, 8 Vertices, 12 Dreiecke, Normalen nach außen.
    static let cubePositions: [SIMD3<Float>] = [
        [0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0],
        [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1],
    ]
    static let cubeTriangles: [SIMD3<UInt32>] = [
        [0, 3, 2], [0, 2, 1],   // z = 0
        [4, 5, 6], [4, 6, 7],   // z = 1
        [0, 1, 5], [0, 5, 4],   // y = 0
        [3, 7, 6], [3, 6, 2],   // y = 1
        [0, 4, 7], [0, 7, 3],   // x = 0
        [1, 2, 6], [1, 6, 5],   // x = 1
    ]
    var cube: TriangleMesh { TriangleMesh(positions: Self.cubePositions, triangles: Self.cubeTriangles) }

    /// Wie aus einer Photogrammetrie-Datei mit Nähten: jedes Dreieck hat eigene Vertices.
    var unweldedCube: TriangleMesh {
        var m = TriangleMesh()
        for t in Self.cubeTriangles {
            let base = UInt32(m.positions.count)
            m.positions += [Self.cubePositions[Int(t.x)], Self.cubePositions[Int(t.y)], Self.cubePositions[Int(t.z)]]
            m.triangles.append(SIMD3(base, base + 1, base + 2))
        }
        return m
    }

    func without(_ indices: Set<Int>, from mesh: TriangleMesh) -> TriangleMesh {
        var m = mesh
        m.triangles = m.triangles.enumerated().filter { !indices.contains($0.offset) }.map(\.element)
        return m
    }

    // MARK: Analyse

    @Test func closedCubeIsWatertightWithUnitVolume() {
        let a = cube.analysis()
        #expect(a.triangleCount == 12)
        #expect(a.isWatertight)
        #expect(a.holeCount == 0)
        #expect(a.boundaryEdgeCount == 0)
        #expect(a.nonManifoldEdgeCount == 0)
        #expect(a.flippedEdgeCount == 0)
        #expect(abs(a.volume - 1) < 1e-9)
        #expect(a.boundsMin == SIMD3<Float>(0, 0, 0))
        #expect(a.boundsMax == SIMD3<Float>(1, 1, 1))
    }

    @Test func emptyMeshIsNotWatertight() {
        let a = TriangleMesh().analysis()
        #expect(!a.isWatertight)
        #expect(a.volume == 0)
        #expect(a.boundsMin == .zero)
    }

    @Test func thirdTriangleOnEdgeIsNonManifold() {
        var m = cube
        m.positions.append([0.5, -1, -1])
        m.triangles.append([0, 1, 8])   // teilt Kante 0–1 mit zwei Würfeldreiecken
        let a = m.analysis()
        #expect(a.nonManifoldEdgeCount == 1)
        #expect(a.boundaryEdgeCount == 2)
        #expect(!a.isWatertight)
    }

    @Test func analysisRoundTripsThroughJSON() throws {
        let a = cube.analysis()
        let decoded = try JSONDecoder().decode(PrintAnalysis.self, from: JSONEncoder().encode(a))
        #expect(decoded == a)
    }

    // MARK: Schweißen

    @Test func duplicatedSeamVerticesAreWelded() {
        let raw = unweldedCube
        #expect(raw.positions.count == 36)
        #expect(!raw.analysis().isWatertight)
        #expect(raw.analysis().holeCount == 12)   // jedes Dreieck eine Insel

        let welded = raw.welded()
        #expect(welded.positions.count == 8)
        #expect(welded.triangles.count == 12)
        let a = welded.analysis()
        #expect(a.isWatertight)
        #expect(abs(a.volume - 1) < 1e-6)
    }

    @Test func nearlyEqualPositionsMergeWithinTolerance() {
        var raw = unweldedCube
        raw.positions = raw.positions.map { $0 + SIMD3<Float>(repeating: 1e-8) }
        raw.positions[0] += [2e-8, 0, 0]
        #expect(raw.welded(tolerance: 1e-5).analysis().isWatertight)
    }

    @Test func degenerateTrianglesAreRemoved() {
        var m = cube
        m.triangles.append([0, 0, 1])          // doppelter Index
        m.positions.append([2, 0, 0])
        m.triangles.append([0, 1, 8])          // kollinear, Fläche 0
        let welded = m.welded()
        #expect(welded.triangles.count == 12)
        #expect(welded.positions.count == 8)   // unbenutzter Vertex fällt weg
        #expect(welded.analysis().isWatertight)
    }

    @Test func nonFinitePositionsDropTheirTriangles() {
        var m = cube
        m.positions.append([.nan, 0, 0])
        m.triangles.append([0, 1, 8])
        #expect(m.welded().triangles.count == 12)
    }

    // MARK: Löcher

    @Test func missingTriangleIsOneHoleAndGetsFilled() {
        let holed = without([3], from: cube)
        let before = holed.analysis()
        #expect(before.holeCount == 1)
        #expect(before.boundaryEdgeCount == 3)
        #expect(!before.isWatertight)

        let filled = holed.filledHoles().analysis()
        #expect(filled.isWatertight)
        #expect(filled.flippedEdgeCount == 0)
        #expect(abs(filled.volume - 1) < 1e-6)
    }

    @Test func missingFaceIsOneHoleAndGetsFilled() {
        let holed = without([2, 3], from: cube)
        let loops = holed.boundaryLoops()
        #expect(loops.count == 1)
        #expect(loops.first?.count == 4)

        let filled = holed.filledHoles()
        #expect(filled.positions.count == 9)   // Schwerpunkt als neuer Vertex
        let a = filled.analysis()
        #expect(a.isWatertight)
        #expect(a.flippedEdgeCount == 0)
        #expect(abs(a.volume - 1) < 1e-6)
    }

    @Test func twoHolesAreFilledIndependently() {
        let holed = without([2, 3, 0, 1], from: cube)   // Boden und Deckel fehlen
        #expect(holed.analysis().holeCount == 2)
        let a = holed.filledHoles().analysis()
        #expect(a.isWatertight)
        #expect(abs(a.volume - 1) < 1e-6)
    }

    @Test func boundaryLoopFollowsEdgeDirection() throws {
        let holed = without([3], from: cube)   // fehlt [4, 6, 7] → Randkanten 6→4, 7→6, 4→7
        let loop = try #require(holed.boundaryLoops().first)
        let edges = Set(loop.indices.map { "\(loop[$0])→\(loop[($0 + 1) % loop.count])" })
        #expect(edges == ["6→4", "4→7", "7→6"])
    }

    @Test func inconsistentWindingYieldsOpenChainWithoutHanging() {
        // Zwei Dreiecke mit gleicher Richtung auf der gemeinsamen Kante 2→0.
        let m = TriangleMesh(positions: [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]],
                             triangles: [[0, 1, 2], [2, 0, 3]])
        let scan = m.boundaryScan()
        #expect(scan.openChains >= 1)
        #expect(m.analysis().flippedEdgeCount == 1)
        _ = m.filledHoles()   // darf nicht hängen oder abstürzen
    }

    // MARK: Schnitt

    @Test func cutHalvesCubeAndClosesFlatBottom() {
        let cut = cube.cut(belowY: 0.5)
        let a = cut.analysis()
        #expect(a.isWatertight)
        #expect(a.flippedEdgeCount == 0)
        #expect(abs(a.volume - 0.5) < 1e-6)
        #expect(abs(a.boundsMin.y - 0.5) < 1e-6)
        #expect(a.boundsMax.y == 1)
        #expect(cut.positions.allSatisfy { $0.y >= 0.5 })
    }

    @Test func cutSharesIntersectionPointsOnCommonEdges() {
        let cut = cube.cut(belowY: 0.5)
        let onPlane = cut.positions.filter { $0.y == 0.5 }
        // 4 senkrechte Würfelkanten + 4 Flächendiagonalen kreuzen die Ebene, dazu der Deckel-Schwerpunkt.
        #expect(onPlane.count == 9)
    }

    @Test func cutAtUnevenHeightKeepsCorrectVolume() {
        let a = cube.cut(belowY: 0.3).analysis()
        #expect(a.isWatertight)
        #expect(abs(a.volume - 0.7) < 1e-5)
    }

    @Test func cutThroughVerticesOnPlaneKeepsEverything() {
        let a = cube.cut(belowY: 0).analysis()
        #expect(a.triangleCount == 12)
        #expect(a.isWatertight)
        #expect(abs(a.volume - 1) < 1e-9)
    }

    @Test func cutBelowEverythingRemovesNothing() {
        let cut = cube.cut(belowY: -5)
        #expect(cut.triangles.count == 12)
        #expect(cut.positions.count == 8)
        #expect(cut.analysis().isWatertight)
    }

    @Test func cutAboveEverythingLeavesEmptyMesh() {
        let cut = cube.cut(belowY: 2)
        #expect(cut.triangles.isEmpty)
        #expect(cut.positions.isEmpty)
    }

    @Test func printReadyRepairsSeamsHoleAndCuts() {
        var raw = unweldedCube
        raw.triangles.removeLast()   // ein Loch obendrein
        let a = raw.printReady(cutHeight: 0.25).analysis()
        #expect(a.isWatertight)
        #expect(a.holeCount == 0)
        #expect(abs(a.volume - 0.75) < 1e-5)
        #expect(abs(a.boundsMin.y - 0.25) < 1e-6)
    }

    @Test func printReadyWithoutCutKeepsShape() {
        let a = unweldedCube.printReady(cutHeight: nil).analysis()
        #expect(a.isWatertight)
        #expect(abs(a.volume - 1) < 1e-6)
    }

    // MARK: STL

    func float(_ data: Data, at offset: Int) -> Float {
        Float(bitPattern: uint32(data, at: offset))
    }

    func uint32(_ data: Data, at offset: Int) -> UInt32 {
        let b = [UInt8](data[offset..<offset + 4])
        return UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
    }

    @Test func stlHasExpectedLayout() {
        let data = cube.stlBinary(scale: 1)
        #expect(data.count == 84 + 50 * 12)
        #expect(uint32(data, at: 80) == 12)
        let header = String(decoding: data.prefix(5), as: UTF8.self)
        #expect(header.lowercased() != "solid")
        #expect(data.prefix(80).count == 80)
    }

    @Test func stlWritesNormalsAndScaledVertices() {
        let data = cube.stlBinary(scale: 1000)   // Meter → Millimeter
        // Erstes Dreieck [0, 3, 2] auf z = 0, Normale −z.
        let base = 84
        #expect(float(data, at: base) == 0)
        #expect(float(data, at: base + 4) == 0)
        #expect(float(data, at: base + 8) == -1)
        // Zweiter Vertex = Position 3 = (0, 1, 0) m → (0, 1000, 0) mm.
        #expect(float(data, at: base + 24) == 0)
        #expect(float(data, at: base + 28) == 1000)
        #expect(float(data, at: base + 32) == 0)
        // Dritter Vertex = Position 2 = (1, 1, 0).
        #expect(float(data, at: base + 36) == 1000)
        // Attributfeld 0.
        #expect(data[base + 48] == 0 && data[base + 49] == 0)
    }

    @Test func stlOfEmptyMeshIsJustHeader() {
        let data = TriangleMesh().stlBinary()
        #expect(data.count == 84)
        #expect(uint32(data, at: 80) == 0)
    }
}
