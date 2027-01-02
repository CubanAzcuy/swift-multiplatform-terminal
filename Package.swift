// swift-tools-version:6.0
import PackageDescription

// The neighbours come from GitHub, or from the folder SWIFT_MULTIPLATFORM_LOCAL, where each has its repo's name.
func library(_ repo: String) -> Package.Dependency {
    Context.environment["SWIFT_MULTIPLATFORM_LOCAL"].map { .package(path: "\($0)/\(repo)") } ?? .package(url: "https://github.com/CubanAzcuy/\(repo).git", branch: "main")
}
let runtime = Target.Dependency.product(name: "SwiftMultiplatformRuntime", package: "swift-multiplatform")

let package = Package(
    name: "swift-multiplatform-terminal",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SwiftMultiplatformTerminal", targets: ["SwiftMultiplatformTerminal"])],
    dependencies: [library("swift-multiplatform")],
    targets: [
        // Compose for a terminal: the runtime alone, with a small tree of nodes measured and drawn in whole character cells.
        .target(name: "SwiftMultiplatformTerminal", dependencies: [runtime]),
        .testTarget(name: "SwiftMultiplatformTerminalTests", dependencies: ["SwiftMultiplatformTerminal", runtime]),
        // A code reader and editor made with it. Not a product: run it here with `swift run RexCode file`.
        .executableTarget(name: "RexCode", dependencies: ["SwiftMultiplatformTerminal", runtime], path: "Examples/RexCode"),
        .testTarget(name: "RexCodeTests", dependencies: ["RexCode", "SwiftMultiplatformTerminal", runtime]),
    ],
    swiftLanguageModes: [.v5]
)
