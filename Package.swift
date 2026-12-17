// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Nubo",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CCurl",
            path: "Sources/CCurl",
            linkerSettings: [.linkedLibrary("curl")]
        ),
        .executableTarget(
            name: "Nubo",
            dependencies: ["CCurl"],
            path: "Sources/Nubo",
            swiftSettings: [.unsafeFlags(["-Onone"], .when(configuration: .debug))]
        ),
    ]
)
