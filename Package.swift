// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Contr",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "Contr", path: "Sources/Contr")
    ]
)
