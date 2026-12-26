// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenEncoreAudio",
    platforms: [.iOS("26.0"), .macOS("14.0")],
    products: [.library(name: "OpenEncoreAudio", targets: ["OpenEncoreAudio"])],
    targets: [
        .target(name: "OpenEncoreAudio"),
        .testTarget(name: "OpenEncoreAudioTests", dependencies: ["OpenEncoreAudio"]),
    ],
    swiftLanguageModes: [.v5]
)
