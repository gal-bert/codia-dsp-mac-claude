// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "CodiaDSP",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CodiaKit", targets: ["CodiaKit"]),
        .executable(name: "codia-probe", targets: ["codia-probe"]),
        .executable(name: "CodiaDSP", targets: ["CodiaDSPApp"]),
    ],
    targets: [
        // Protocol, model tables, HID transport, simulator. No UI, no third-party deps.
        .target(
            name: "CodiaKit",
            resources: [.copy("Resources/ModIndex.csv"), .copy("Resources/Param.csv"), .copy("Resources/DevList.csv")],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        // Read-only command-line probe for the first hardware test.
        .executableTarget(name: "codia-probe", dependencies: ["CodiaKit"]),
        // SwiftUI tuning app.
        .executableTarget(name: "CodiaDSPApp", dependencies: ["CodiaKit"]),
        .testTarget(
            name: "CodiaKitTests",
            dependencies: ["CodiaKit"],
            resources: [.copy("Resources/golden_frames.tsv")]
        ),
        .testTarget(name: "CodiaDSPAppTests", dependencies: ["CodiaDSPApp", "CodiaKit"]),
    ]
)
