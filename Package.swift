// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GemmaTranslate",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "GemmaTranslate", targets: ["GemmaTranslate"])
    ],
    targets: [
        .executableTarget(
            name: "GemmaTranslate",
            path: "Sources/GemmaTranslate",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
