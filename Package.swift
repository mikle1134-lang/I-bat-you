// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IBatYou",
    defaultLocalization: "ko",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "IBatYouCore",
            targets: ["IBatYouCore"]
        ),
        .executable(
            name: "IBatYou",
            targets: ["IBatYou"]
        )
    ],
    targets: [
        .target(
            name: "IBatYouCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "IBatYou",
            dependencies: ["IBatYouCore"],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "IBatYouCoreTests",
            dependencies: ["IBatYouCore"]
        )
    ]
)
