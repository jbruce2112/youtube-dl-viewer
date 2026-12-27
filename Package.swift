// swift-tools-version: 6.0

import PackageDescription

#if os(Linux)
let products: [Product] = [
    .executable(name: "YouTubeDLIndexServer", targets: ["YouTubeDLIndexServer"]),
    .library(name: "YouTubeDLViewerCore", targets: ["YouTubeDLViewerCore"]),
]
let dependencies: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-crypto.git", from: "3.12.0"),
]
let coreDependencies: [Target.Dependency] = [
    "CSQLite3",
    .product(name: "Crypto", package: "swift-crypto"),
]
let extraTargets: [Target] = [
    .systemLibrary(
        name: "CSQLite3",
        path: "linux/CSQLite3",
        pkgConfig: "sqlite3",
        providers: [.apt(["libsqlite3-dev"])]
    ),
]
let appTargets: [Target] = []
#else
let products: [Product] = [
    .executable(name: "YouTubeDLViewer", targets: ["YouTubeDLViewer"]),
    .executable(name: "YouTubeDLIndexServer", targets: ["YouTubeDLIndexServer"]),
    .library(name: "YouTubeDLViewerCore", targets: ["YouTubeDLViewerCore"]),
]
let dependencies: [Package.Dependency] = [
    .package(url: "https://github.com/harflabs/SwiftVLC.git", from: "1.1.0"),
]
let coreDependencies: [Target.Dependency] = []
let extraTargets: [Target] = []
let appTargets: [Target] = [
    .executableTarget(
        name: "YouTubeDLViewer",
        dependencies: [
            "YouTubeDLViewerCore",
            .product(name: "SwiftVLC", package: "SwiftVLC"),
        ]
    ),
]
#endif

let package = Package(
    name: "YouTubeDLViewer",
    platforms: [
        .macOS("27.0"),
        .iOS("27.0"),
    ],
    products: products,
    dependencies: dependencies,
    targets: extraTargets + [
        .target(
            name: "YouTubeDLViewerCore",
            dependencies: coreDependencies,
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "YouTubeDLIndexServer",
            dependencies: ["YouTubeDLViewerCore"]
        ),
    ] + appTargets + [
        // Blocks real files and servers as soon as the tests load. Every test target needs it.
        .target(name: "TestGuard", path: "Tests/TestGuard"),
        .testTarget(
            name: "YouTubeDLViewerCoreTests",
            dependencies: ["YouTubeDLViewerCore", "TestGuard"]
        ),
    ]
)
