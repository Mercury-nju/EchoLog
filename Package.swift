// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EchoLog",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "EchoLog", targets: ["EchoLog"])
    ],
    targets: [
        .executableTarget(
            name: "EchoLog",
            path: "Sources/EchoLog",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Speech")
            ]
        )
    ]
)
