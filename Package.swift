// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Termy",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6")
    ],
    targets: [
        .executableTarget(name: "Termy", dependencies: ["SwiftTerm"])
    ],
    swiftLanguageModes: [.v5]
)
