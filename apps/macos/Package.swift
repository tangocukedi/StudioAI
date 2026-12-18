// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Studio",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/SwiftUIX/SwiftUIX.git", exact: "0.3.2")
    ],
    targets: [
        .executableTarget(
            name: "Studio",
            dependencies: ["SwiftUIX"],
            path: ".",
            exclude: ["tests", "Info.plist", "Studio.icns", "build.sh"]
        )
    ]
)
