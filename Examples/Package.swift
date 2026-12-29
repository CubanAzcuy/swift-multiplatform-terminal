// swift-tools-version:6.0
import PackageDescription

// Five small tools. A tool of your own needs no more than one of these targets: see the README.
let terminal = Target.Dependency.product(name: "SwiftMultiplatformTerminal", package: "swift-multiplatform-terminal")
let runtime = Target.Dependency.product(name: "SwiftMultiplatformRuntime", package: "swift-multiplatform")

let package = Package(
    name: "terminal-examples",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(name: "swift-multiplatform-terminal", path: ".."),
        Context.environment["SWIFT_MULTIPLATFORM_LOCAL"].map { .package(path: "\($0)/swift-multiplatform") } ?? .package(url: "https://github.com/CubanAzcuy/swift-multiplatform.git", branch: "main"),
    ],
    targets: [
        .executableTarget(name: "Counter", dependencies: [terminal, runtime]),
        .executableTarget(name: "Updater", dependencies: [terminal, runtime]),
        .executableTarget(name: "Monitor", dependencies: [terminal, runtime]),
        .executableTarget(name: "Pick", dependencies: [terminal, runtime]),
        .executableTarget(name: "Report", dependencies: [terminal, runtime]),     // the one that uses Foundation
        .testTarget(name: "ExamplesTests", dependencies: ["Updater", "Monitor", terminal, runtime]),
    ],
    swiftLanguageModes: [.v5]
)
