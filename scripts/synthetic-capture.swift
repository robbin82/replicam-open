// Replicam · © 2026 nexus-void · https://nexus-void.com
// SPDX-License-Identifier: MIT

// Erzeugt eine künstliche Objektaufnahme für Härtetests der Replicam-Station ohne iPhone:
// ein texturiertes Objekt auf gemusterter Unterlage, aus drei Höhen rundum gerendert.
//
//   swift scripts/synthetic-capture.swift <zielordner> [bilder-pro-ring] [--turntable]
//
// Ergebnis: <zielordner>/images/00000.jpg … — direkt nutzbar mit
//   replicam reconstruct <zielordner> --preset preview
// Mit --turntable steht die Kamera je Runde still, das Objekt dreht sich samt gemusterter
// Tellerauflage, Boden und Rückwand sind einfarbig und bewegen sich nicht. Bilder dann als
// HEIC (Drehteller-Format der App): replicam reconstruct <zielordner> --turntable
// Hinweis: Ohne LiDAR-Tiefe hat das Modell keinen echten Maßstab.
import AppKit
import ImageIO
import SceneKit
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 2 else { print("Aufruf: synthetic-capture.swift <zielordner> [bilder-pro-ring]"); exit(1) }
let out = URL(fileURLWithPath: args[1]).appendingPathComponent("images")
let perRing = args.count >= 3 ? Int(args[2]) ?? 30 : 30
let turntable = args.contains("--turntable")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

/// Zufällige, aber reproduzierbare Fleckentextur — Photogrammetrie braucht Struktur.
func noiseTexture(size: Int, seed: UInt64, hue: CGFloat) -> NSImage {
    var rng = seed
    func next() -> CGFloat { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(rng >> 33) / CGFloat(1 << 31) }
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()
    NSColor(hue: hue, saturation: 0.3, brightness: 0.6, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: size, height: size).fill()
    for _ in 0..<4000 {
        NSColor(hue: hue + (next() - 0.5) * 0.3, saturation: 0.3 + next() * 0.6, brightness: 0.2 + next() * 0.8, alpha: 1).setFill()
        let r = 2 + next() * 18
        NSBezierPath(ovalIn: NSRect(x: next() * CGFloat(size), y: next() * CGFloat(size), width: r, height: r)).fill()
    }
    img.unlockFocus()
    return img
}

let scene = SCNScene()
let object = SCNNode()
let body = SCNNode(geometry: SCNCylinder(radius: 0.05, height: 0.12))
body.geometry?.firstMaterial?.diffuse.contents = noiseTexture(size: 1024, seed: 1, hue: 0.08)
body.position.y = 0.06
let head = SCNNode(geometry: SCNSphere(radius: 0.045))
head.geometry?.firstMaterial?.diffuse.contents = noiseTexture(size: 1024, seed: 2, hue: 0.55)
head.position.y = 0.15
object.addChildNode(body)
object.addChildNode(head)
scene.rootNode.addChildNode(object)

let floor = SCNNode(geometry: SCNPlane(width: 1, height: 1))
floor.eulerAngles.x = -.pi / 2
if turntable {
    // Gemusterte Auflage dreht mit dem Objekt; was stillsteht, ist einfarbig.
    let plate = SCNNode(geometry: SCNCylinder(radius: 0.12, height: 0.004))
    plate.geometry?.firstMaterial?.diffuse.contents = noiseTexture(size: 1024, seed: 3, hue: 0.3)
    plate.position.y = 0.002   // knapp über dem Boden, sonst flackern beide Flächen
    object.addChildNode(plate)
    floor.geometry?.firstMaterial?.diffuse.contents = NSColor(white: 0.85, alpha: 1)
    let wall = SCNNode(geometry: SCNPlane(width: 3, height: 3))
    wall.geometry?.firstMaterial?.diffuse.contents = NSColor(white: 0.85, alpha: 1)
    wall.position = SCNVector3(-0.8, 0.5, 0)
    wall.eulerAngles.y = .pi / 2
    scene.rootNode.addChildNode(wall)
} else {
    floor.geometry?.firstMaterial?.diffuse.contents = noiseTexture(size: 2048, seed: 3, hue: 0.3)
}
scene.rootNode.addChildNode(floor)

for (i, pos) in [SCNVector3(1, 2, 1), SCNVector3(-1, 1.5, -0.5), SCNVector3(0, 3, -1)].enumerated() {
    let light = SCNNode()
    light.light = SCNLight()
    light.light?.type = .omni
    light.light?.intensity = i == 0 ? 900 : 500
    light.position = pos
    scene.rootNode.addChildNode(light)
}
let ambient = SCNNode(); ambient.light = SCNLight(); ambient.light?.type = .ambient; ambient.light?.intensity = 300
scene.rootNode.addChildNode(ambient)

let camera = SCNNode()
camera.camera = SCNCamera()
camera.camera?.fieldOfView = 50
camera.camera?.zNear = 0.01
scene.rootNode.addChildNode(camera)

let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
renderer.scene = scene
renderer.pointOfView = camera

var index = 0
for (elevation, radius) in [(15.0, 0.42), (35.0, 0.40), (60.0, 0.36)] {
    for k in 0..<perRing {
        var az = Double(k) / Double(perRing) * 2 * .pi + elevation / 10
        if turntable {
            object.eulerAngles.y = CGFloat(-az)   // Objekt dreht, Kamera bleibt bei Azimut 0
            az = 0
        }
        let el = elevation * .pi / 180
        camera.position = SCNVector3(radius * cos(el) * cos(az), 0.09 + radius * sin(el), radius * cos(el) * sin(az))
        camera.look(at: SCNVector3(0, 0.09, 0))
        let image = renderer.snapshot(atTime: 0, with: CGSize(width: 2016, height: 1512), antialiasingMode: .multisampling4X)
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { continue }
        if turntable {
            let url = out.appendingPathComponent(String(format: "%05d.heic", index)) as CFURL
            guard let cg = rep.cgImage,
                  let dest = CGImageDestinationCreateWithURL(url, UTType.heic.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { continue }
        } else {
            guard let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else { continue }
            try jpg.write(to: out.appendingPathComponent(String(format: "%05d.jpg", index)))
        }
        index += 1
    }
}
print("\(index) Bilder in \(out.path)")
