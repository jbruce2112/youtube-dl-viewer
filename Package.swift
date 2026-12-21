// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "YouTubeDLViewer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "YouTubeDLViewer", targets: ["YouTubeDLViewer"])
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
            dependencies: ["YouTubeDLViewerCore"]
        ),
        .testTarget(
            name: "YouTubeDLViewerCoreTests",
            dependencies: ["YouTubeDLViewerCore"]
        ),
    ]
)
