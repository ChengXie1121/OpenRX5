// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "RX5Kit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "RX5Kit", targets: ["RX5Kit"]),
    ],
    targets: [
        .target(name: "RX5Kit"),
        .testTarget(
            name: "RX5KitTests",
            dependencies: ["RX5Kit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
