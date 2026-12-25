// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "BigIsland",
    platforms: [.macOS("14.4")],
    // Формулы LaTeX в чате: рисует CoreText'ом, без WebView.
    dependencies: [.package(url: "https://github.com/mgriebling/SwiftMath.git", exact: "1.7.3")],
    targets: [
        .executableTarget(
            name: "BigIsland",
            dependencies: ["SwiftMath"],
            path: "Sources/BigIsland",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
