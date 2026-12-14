// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpaceAtlas",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SpaceAtlas", targets: ["SpaceAtlas"])],
    targets: [
        .target(name: "AtlasCore"),
        .executableTarget(name: "SpaceAtlas", dependencies: ["AtlasCore"], resources: [
            .copy("Resources/StarryNight.png"),
            .copy("Resources/Sounds"),
            .copy("Resources/Scenes"),
            .copy("Resources/DialTransition.metallib"),
        ]),
        .testTarget(name: "AtlasCoreTests", dependencies: ["AtlasCore"]),
        .testTarget(name: "SpaceAtlasTests", dependencies: ["SpaceAtlas"]),
    ]
)
