// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Slip",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "SlipCore",
            targets: ["SlipCore"]
        ),
        .executable(
            name: "Slip",
            targets: ["Slip"]
        )
    ],
    targets: [
        .target(
            name: "SlipCore",
            path: "Sources/SlipCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("Network"),
                .linkedFramework("CoreImage"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("WebKit")
            ]
        ),
        .executableTarget(
            name: "Slip",
            dependencies: ["SlipCore"],
            path: "Sources/Slip"
        ),
        .testTarget(
            name: "SlipTests",
            dependencies: ["SlipCore"],
            path: "Tests/SlipTests"
        )
    ]
)
