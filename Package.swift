// swift-tools-version:5.9
import PackageDescription

var targets: [Target] = [
    .target(name: "CoveCore"),
    .testTarget(name: "CoveCoreTests", dependencies: ["CoveCore"]),
]
var products: [Product] = []
#if os(macOS)
targets += [
    .target(name: "CoveProbe"),
    .executableTarget(name: "Cove", dependencies: ["CoveCore", "CoveProbe"], linkerSettings: [.linkedLibrary("sqlite3")]),
    .executableTarget(name: "cove-host", dependencies: ["CoveCore"]),
    .executableTarget(name: "engine-stub"),
    // Loaded into the engine process: the hooks that make room for Cove's interface, and the interface itself.
    .target(name: "ShellHooks", cSettings: [.unsafeFlags(["-fobjc-arc"])], linkerSettings: [.linkedFramework("AppKit")]),
    .target(name: "CoveShell", dependencies: ["CoveCore", "ShellHooks"],
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("QuartzCore"), .linkedFramework("WebKit")]),
]
products += [
    .executable(name: "Cove", targets: ["Cove"]),
    .executable(name: "cove-host", targets: ["cove-host"]),
    .executable(name: "engine-stub", targets: ["engine-stub"]),
    .library(name: "CoveShell", type: .dynamic, targets: ["CoveShell"]),
]
#endif

let package = Package(name: "Cove", platforms: [.macOS(.v13)], products: products, targets: targets)
