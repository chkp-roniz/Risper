// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Risper",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(name: "Risper", targets: ["Risper"])
    ],
    targets: [
        .target(
            name: "RisperTranscription",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "Risper",
            dependencies: ["RisperTranscription"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "RisperTests",
            dependencies: ["RisperTranscription"]
        )
    ]
)
