// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SelectionTranslate",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "SelectionTranslate", targets: ["SelectionTranslate"])],
    targets: [
        .target(name: "TranslationCore"),
        .executableTarget(name: "SelectionTranslate", dependencies: ["TranslationCore"]),
        .testTarget(name: "TranslationCoreTests", dependencies: ["TranslationCore"])
    ],
    swiftLanguageModes: [.v5]
)
