// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ComputerVitals",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ComputerVitals", targets: ["ComputerVitals"]),
        .executable(name: "vitals-probe", targets: ["VitalsProbe"]),
        .library(name: "VitalsCore", targets: ["VitalsCore"]),
    ],
    targets: [
        // Pure data + sampling layer. No SwiftUI, so it is testable headlessly
        // and reusable by a future menu-bar scene.
        .target(name: "VitalsCore"),

        // Presentation layer. Lives in a library so view models are testable;
        // the executable below is only the @main entry point.
        .target(name: "VitalsUI", dependencies: ["VitalsCore"]),

        .executableTarget(name: "ComputerVitals", dependencies: ["VitalsUI"]),

        // P0 command-line target: proves every sampler and the quota parser
        // with no UI in the way.
        .executableTarget(name: "VitalsProbe", dependencies: ["VitalsCore"]),

        .testTarget(name: "VitalsCoreTests", dependencies: ["VitalsCore"]),
        .testTarget(name: "VitalsUITests", dependencies: ["VitalsUI"]),
    ],
    swiftLanguageModes: [.v6]
)
