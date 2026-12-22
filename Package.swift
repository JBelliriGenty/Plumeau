// swift-tools-version:5.9
import PackageDescription

var targets: [Target] = [
    .target(name: "PlumeauCore"),
    .testTarget(name: "PlumeauCoreTests", dependencies: ["PlumeauCore"]),
]

// L'interface n'existe que sur macOS ; le moteur se teste aussi sous Linux.
#if os(macOS)
targets += [
    .target(name: "PlumeauSystem", dependencies: ["PlumeauCore"]),
    .executableTarget(name: "Plumeau", dependencies: ["PlumeauCore", "PlumeauSystem"]),
    // Livré sous le nom « plumeau » : ici, il se confondrait avec Plumeau sur un disque qui ignore la casse.
    .executableTarget(name: "PlumeauCLI", dependencies: ["PlumeauCore", "PlumeauSystem"]),
]
#endif

let package = Package(name: "Plumeau", platforms: [.macOS(.v14)], targets: targets)
