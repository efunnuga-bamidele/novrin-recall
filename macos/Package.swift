// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "novrin-recall",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../novrin-kit")],
    targets: [
        // Fast also in a debug build: the tests search twenty thousand documents
        .target(name: "RecallCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))], linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "NovrinRecall", dependencies: [
            "RecallCore", .product(name: "NovrinKit", package: "novrin-kit"), .product(name: "NovrinUI", package: "novrin-kit"),
        ]),
        .testTarget(name: "RecallCoreTests", dependencies: ["RecallCore", "NovrinRecall"], resources: [.copy("Bench")]),
        .testTarget(name: "NovrinRecallTests", dependencies: ["NovrinRecall", "RecallCore"]),
    ],
    swiftLanguageModes: [.v6]
)
