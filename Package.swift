// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CedarNotes",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "CedarNotes",
            path: "Sources/CedarNotes"
        )
    ]
)
