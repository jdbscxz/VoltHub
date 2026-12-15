// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VoltHub",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "VoltHub", targets: ["VoltHub"]),
        .executable(name: "VoltHubFanHelper", targets: ["VoltHubFanHelper"])
    ],
    targets: [
        .executableTarget(
            name: "VoltHub",
            path: "Sources/VoltHub",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts")
            ]
        ),
        .executableTarget(
            name: "VoltHubFanHelper",
            path: "Sources/VoltHubFanHelper",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        )
    ]
)
