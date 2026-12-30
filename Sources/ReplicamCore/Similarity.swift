// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation
import simd

/// Ähnlichkeitstransformation: gleichmäßig skalieren, drehen, verschieben — in dieser Reihenfolge,
/// wie Apples Photogrammetrie ihre `Transform` anwendet.
public struct Similarity: Sendable, Equatable, Codable {
    public var scale: Double
    public var rotation: simd_quatd
    public var translation: SIMD3<Double>

    public init(scale: Double = 1, rotation: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1),
                translation: SIMD3<Double> = .zero) {
        self.scale = scale
        self.rotation = rotation
        self.translation = translation
    }

    public static let identity = Similarity()

    public func apply(_ p: SIMD3<Double>) -> SIMD3<Double> {
        rotation.act(p * scale) + translation
    }

    /// Erst `self`, danach `next`.
    public func then(_ next: Similarity) -> Similarity {
        Similarity(scale: next.scale * scale,
                   rotation: (next.rotation * rotation).normalized,
                   translation: next.apply(translation))
    }

    // simd_quatd ist nicht Codable — als [x, y, z, w] speichern.
    enum CodingKeys: String, CodingKey { case scale, rotation, translation }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scale = try c.decode(Double.self, forKey: .scale)
        let q = try c.decode([Double].self, forKey: .rotation)
        let t = try c.decode([Double].self, forKey: .translation)
        guard q.count == 4, t.count == 3 else {
            throw DecodingError.dataCorruptedError(forKey: .rotation, in: c, debugDescription: "Quaternion/Verschiebung unvollständig")
        }
        rotation = simd_quatd(ix: q[0], iy: q[1], iz: q[2], r: q[3])
        translation = SIMD3(t[0], t[1], t[2])
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(scale, forKey: .scale)
        let v = rotation.vector
        try c.encode([v.x, v.y, v.z, v.w], forKey: .rotation)
        try c.encode([translation.x, translation.y, translation.z], forKey: .translation)
    }

    /// Beste Ähnlichkeitstransformation, die `source` auf `target` abbildet (kleinste Quadrate,
    /// Horn 1987). Für Räume: Kamerapositionen der Photogrammetrie → ARKit-Welt. ARKit misst in
    /// Metern und kennt die Schwerkraft — so steht der Raum aufrecht und hat echte Maße.
    /// `nil` bei weniger als drei Paaren oder wenn alle Punkte (fast) zusammenfallen.
    public static func estimate(from source: [SIMD3<Double>], to target: [SIMD3<Double>]) -> Similarity? {
        guard source.count == target.count, source.count >= 3 else { return nil }
        let n = Double(source.count)
        let ca = source.reduce(.zero, +) / n
        let cb = target.reduce(.zero, +) / n
        var s = [[Double]](repeating: [0, 0, 0], count: 3)
        var spreadA = 0.0, spreadB = 0.0
        for (a, b) in zip(source, target) {
            let da = a - ca, db = b - cb
            spreadA += simd_length_squared(da)
            spreadB += simd_length_squared(db)
            for i in 0..<3 { for j in 0..<3 { s[i][j] += da[i] * db[j] } }
        }
        guard spreadA > 1e-12, spreadB > 1e-12 else { return nil }
        let (xx, xy, xz) = (s[0][0], s[0][1], s[0][2])
        let (yx, yy, yz) = (s[1][0], s[1][1], s[1][2])
        let (zx, zy, zz) = (s[2][0], s[2][1], s[2][2])
        let m: [[Double]] = [
            [xx + yy + zz, yz - zy, zx - xz, xy - yx],
            [yz - zy, xx - yy - zz, xy + yx, zx + xz],
            [zx - xz, xy + yx, -xx + yy - zz, yz + zy],
            [xy - yx, zx + xz, yz + zy, -xx - yy + zz],
        ]
        let q = largestEigenvector(m) // (w, x, y, z)
        let rotation = simd_quatd(ix: q[1], iy: q[2], iz: q[3], r: q[0]).normalized
        let scale = (spreadB / spreadA).squareRoot()
        return Similarity(scale: scale, rotation: rotation, translation: cb - rotation.act(ca * scale))
    }

    /// Mittlerer Restfehler relativ zur Ausdehnung von `target` (0 = deckungsgleich).
    public func relativeResidual(from source: [SIMD3<Double>], to target: [SIMD3<Double>]) -> Double {
        guard !target.isEmpty, source.count == target.count else { return .infinity }
        let center = target.reduce(.zero, +) / Double(target.count)
        let spread = target.map { simd_length_squared($0 - center) }.reduce(0, +)
        let error = zip(source, target).map { simd_length_squared(apply($0) - $1) }.reduce(0, +)
        return spread > 0 ? (error / spread).squareRoot() : .infinity
    }

    /// Eigenvektor zum größten Eigenwert einer symmetrischen 4×4-Matrix (Jacobi-Verfahren).
    static func largestEigenvector(_ input: [[Double]]) -> [Double] {
        var a = input
        var v = (0..<4).map { i in (0..<4).map { $0 == i ? 1.0 : 0.0 } }
        for _ in 0..<64 {
            var off = 0.0
            for i in 0..<4 { for j in (i + 1)..<4 { off += a[i][j] * a[i][j] } }
            if off < 1e-24 { break }
            for p in 0..<3 {
                for q in (p + 1)..<4 where abs(a[p][q]) > 1e-300 {
                    let theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
                    let t = (theta >= 0 ? 1 : -1) / (abs(theta) + (theta * theta + 1).squareRoot())
                    let c = 1 / (t * t + 1).squareRoot(), sn = t * c
                    for k in 0..<4 {
                        let akp = a[k][p], akq = a[k][q]
                        a[k][p] = c * akp - sn * akq
                        a[k][q] = sn * akp + c * akq
                    }
                    for k in 0..<4 {
                        let apk = a[p][k], aqk = a[q][k]
                        a[p][k] = c * apk - sn * aqk
                        a[q][k] = sn * apk + c * aqk
                    }
                    for k in 0..<4 {
                        let vkp = v[k][p], vkq = v[k][q]
                        v[k][p] = c * vkp - sn * vkq
                        v[k][q] = sn * vkp + c * vkq
                    }
                }
            }
        }
        let best = (0..<4).max { a[$0][$0] < a[$1][$1] }!
        return (0..<4).map { v[$0][best] }
    }
}
