// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "YouTubeDLViewer",
    platforms: [
        .macOS("27.0"),
        .iOS("27.0"),
    ],
    products: [
        .executable(name: "YouTubeDLViewer", targets: ["YouTubeDLViewer"]),
        .library(name: "YouTubeDLViewerCore", targets: ["YouTubeDLViewerCore"]),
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
