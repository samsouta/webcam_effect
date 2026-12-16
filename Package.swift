// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ChawEffects",
    platforms: [.macOS("15.0"), .iOS(.v17)],
    products: [.library(name: "ChawEffects", targets: ["ChawEffects"])],
    targets: [
        .target(name: "ChawEffects", resources: [
            .copy("Art/itachi_crow_vanish_60_frames"),
            .copy("Art/blood_animation_24_frames"),
            .copy("Art/sharingan-eye.png")
        ]),
        .testTarget(name: "ChawEffectsTests", dependencies: ["ChawEffects"])
    ]
)
