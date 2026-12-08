// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DeskHush",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "DeskHush",
            path: "Sources"
        )
    ]
)
