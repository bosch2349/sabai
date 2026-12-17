// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "UniversalAssistant",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "UniversalAssistant", targets: ["UniversalAssistant"]),
        .executable(name: "ua-cli", targets: ["UACLI"]),
    ],
    targets: [
        .target(name: "AssistantCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "UniversalAssistant", dependencies: ["AssistantCore"]),
        .executableTarget(name: "UACLI", dependencies: ["AssistantCore"]),
        .executableTarget(name: "SabaiReader", dependencies: ["AssistantCore"]),
        .testTarget(name: "AssistantCoreTests", dependencies: ["AssistantCore"]),
    ]
)
