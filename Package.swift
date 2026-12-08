// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ViaBar",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "ViaBar",
            path: "Sources/ViaBar",
            resources: [
                .copy("../../Resources/Epomaker_Split70.json")
            ],
            swiftSettings: [.unsafeFlags(["-suppress-warnings"])]
        )
    ]
)
