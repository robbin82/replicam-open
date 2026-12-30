// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

import Foundation

/// Graustufenbild (8 Bit, zeilenweise). Plattformneutral, damit die Analyse
/// ohne CoreVideo testbar ist; die Adapter in App und Station füllen es.
public struct LumaImage: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(width > 0 && height > 0, "Bildgröße muss positiv sein")
        precondition(pixels.count == width * height, "Pixelanzahl passt nicht zu \(width)×\(height)")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    @inline(__always)
    func at(_ x: Int, _ y: Int) -> Int { Int(pixels[y * width + x]) }
}

/// Messwerte eines Bildes. Alle Größen sind auflösungsunabhängig,
/// damit Schwellen für Testbild (klein) und Vollbild gleich gelten.
public struct QualityMetrics: Sendable, Equatable, Codable {
    /// Mittlere Helligkeit 0…1.
    public var meanLuma: Double
    /// Standardabweichung der Helligkeit 0…0,5 — globaler Kontrast.
    public var contrast: Double
    /// Anteil ausgebrannter Pixel (≥ 250).
    public var clippedHighlights: Double
    /// Anteil abgesoffener Pixel (≤ 5).
    public var clippedShadows: Double
    /// Varianz des Laplace-Operators, normiert auf 0…1-Helligkeit. Maß für Schärfe.
    public var sharpness: Double
    /// Anteil der Pixel mit deutlichem Gradienten — Maß für Oberflächenstruktur,
    /// die die Photogrammetrie zum Wiederfinden von Punkten braucht.
    public var textureCoverage: Double

    public init(meanLuma: Double, contrast: Double, clippedHighlights: Double,
                clippedShadows: Double, sharpness: Double, textureCoverage: Double) {
        self.meanLuma = meanLuma
        self.contrast = contrast
        self.clippedHighlights = clippedHighlights
        self.clippedShadows = clippedShadows
        self.sharpness = sharpness
        self.textureCoverage = textureCoverage
    }
}

public enum ImageQuality {
    /// Gradientenschwelle (0…255-Skala), ab der ein Pixel als „strukturiert“ zählt.
    static let textureGradientThreshold = 12

    public static func analyze(_ image: LumaImage) -> QualityMetrics {
        let n = Double(image.pixels.count)
        var sum = 0.0, sumSq = 0.0
        var high = 0, low = 0
        for p in image.pixels {
            let v = Double(p)
            sum += v
            sumSq += v * v
            if p >= 250 { high += 1 }
            if p <= 5 { low += 1 }
        }
        let mean = sum / n
        let variance = max(0, sumSq / n - mean * mean)

        let (lapVar, texture) = laplacianAndTexture(image)

        return QualityMetrics(
            meanLuma: mean / 255,
            contrast: variance.squareRoot() / 255,
            clippedHighlights: Double(high) / n,
            clippedShadows: Double(low) / n,
            sharpness: lapVar / (255 * 255),
            textureCoverage: texture
        )
    }

    /// Laplace-Varianz und Strukturanteil in einem Durchlauf über das Innere des Bildes.
    private static func laplacianAndTexture(_ img: LumaImage) -> (Double, Double) {
        guard img.width >= 3, img.height >= 3 else { return (0, 0) }
        var sum = 0.0, sumSq = 0.0, count = 0.0, textured = 0
        for y in 1..<(img.height - 1) {
            for x in 1..<(img.width - 1) {
                let c = img.at(x, y)
                let l = img.at(x - 1, y), r = img.at(x + 1, y)
                let u = img.at(x, y - 1), d = img.at(x, y + 1)
                let lap = Double(l + r + u + d - 4 * c)
                sum += lap
                sumSq += lap * lap
                count += 1
                if max(abs(r - l), abs(d - u)) >= textureGradientThreshold { textured += 1 }
            }
        }
        let mean = sum / count
        return (max(0, sumSq / count - mean * mean), Double(textured) / count)
    }

    /// Verkleinert per Mittelwert auf höchstens `maxSide` — das Testbild muss
    /// in Millisekunden ausgewertet sein, nicht in Sekunden.
    public static func downsample(_ image: LumaImage, maxSide: Int) -> LumaImage {
        let factor = Int((Double(max(image.width, image.height)) / Double(maxSide)).rounded(.up))
        guard factor > 1 else { return image }
        let w = image.width / factor, h = image.height / factor
        var out = [UInt8](repeating: 0, count: w * h)
        let area = factor * factor
        for y in 0..<h {
            for x in 0..<w {
                var acc = 0
                for dy in 0..<factor {
                    let row = (y * factor + dy) * image.width
                    for dx in 0..<factor { acc += Int(image.pixels[row + x * factor + dx]) }
                }
                out[y * w + x] = UInt8(acc / area)
            }
        }
        return LumaImage(width: w, height: h, pixels: out)
    }
}
