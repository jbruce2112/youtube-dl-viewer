// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "YouTubeDLViewer",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "YouTubeDLViewer", targets: ["YouTubeDLViewer"])
    ],
    dependencies: [
        .package(url: "https://github.com/harflabs/SwiftVLC.git", from: "1.1.0")
    ],
    targets: [
        .target(
            name: "YouTubeDLViewerCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "YouTubeDLViewer",
            dependencies: [
                "YouTubeDLViewerCore",
                .product(name: "SwiftVLC", package: "SwiftVLC"),
            ]
        ),
        .testTarget(
            name: "YouTubeDLViewerCoreTests",
            dependencies: ["YouTubeDLViewerCore"]
        ),
    ]
)
