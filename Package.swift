// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AutoSky",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AutoSky", targets: ["AutoSky"])
    ],
    targets: [
        .executableTarget(
            name: "AutoSky",
            path: "Sources/AutoSky",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Speech"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon")
            ]
        )
    ]
)
