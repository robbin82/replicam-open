// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Replicam",
    defaultLocalization: "en",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "ReplicamCore", targets: ["ReplicamCore"]),
        .library(name: "ReplicamTransport", targets: ["ReplicamTransport"]),
        .executable(name: "replicam", targets: ["ReplicamStation"]),
    ],
    targets: [
        // Reine Logik ohne Geräteabhängigkeit: Bildanalyse, Hinweise, Planung, Protokoll.
        .target(name: "ReplicamCore", resources: [.process("Resources")]),
        // Netzwerk (Bonjour + TLS-PSK) — gemeinsam für iPhone und Mac.
        .target(name: "ReplicamTransport", dependencies: ["ReplicamCore"]),
        // Rechenstation auf dem Mac.
        .target(name: "StationKit", dependencies: ["ReplicamCore", "ReplicamTransport"]),
        .executableTarget(name: "ReplicamStation", dependencies: ["StationKit"]),
        .testTarget(name: "ReplicamCoreTests", dependencies: ["ReplicamCore"]),
        .testTarget(name: "ReplicamTransportTests", dependencies: ["ReplicamTransport"]),
        .testTarget(name: "StationKitTests", dependencies: ["StationKit"]),
    ]
)
