// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

@testable import ReplicamCore

/// Synthetische Testbilder mit bekannten Eigenschaften.
enum TestImages {
    static func flat(_ value: UInt8, size: Int = 256) -> LumaImage {
        LumaImage(width: size, height: size, pixels: .init(repeating: value, count: size * size))
    }

    /// Schachbrett mit harten Kanten — scharf und strukturreich.
    static func checker(cell: Int = 8, low: UInt8 = 60, high: UInt8 = 190, size: Int = 256) -> LumaImage {
        var px = [UInt8](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                px[y * size + x] = ((x / cell + y / cell) % 2 == 0) ? low : high
            }
        }
        return LumaImage(width: size, height: size, pixels: px)
    }

    /// Box-Weichzeichner, simuliert Verwacklung/Unschärfe.
    static func blurred(_ img: LumaImage, radius: Int) -> LumaImage {
        var out = img.pixels
        for y in 0..<img.height {
            for x in 0..<img.width {
                var acc = 0, n = 0
                for dy in -radius...radius {
                    for dx in -radius...radius {
                        let xx = x + dx, yy = y + dy
                        guard xx >= 0, yy >= 0, xx < img.width, yy < img.height else { continue }
                        acc += Int(img.pixels[yy * img.width + xx]); n += 1
                    }
                }
                out[y * img.width + x] = UInt8(acc / n)
            }
        }
        return LumaImage(width: img.width, height: img.height, pixels: out)
    }

    /// Ersetzt einen Anteil der Pixel (oben beginnend) durch `value`.
    static func withPatch(_ img: LumaImage, fraction: Double, value: UInt8) -> LumaImage {
        var px = img.pixels
        let count = Int(Double(px.count) * fraction)
        for i in 0..<count { px[i] = value }
        return LumaImage(width: img.width, height: img.height, pixels: px)
    }
}
