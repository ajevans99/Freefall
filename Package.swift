// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "Freefall",
  platforms: [
    .macOS(.v26)
  ],
  products: [
    .executable(name: "Freefall", targets: ["Freefall"]),
    .library(name: "CommandLanguage", targets: ["CommandLanguage"]),
    .library(name: "Engine", targets: ["Engine"]),
    .library(name: "Backends", targets: ["Backends"]),
    .library(name: "Client", targets: ["Client"]),
    .library(name: "Voice", targets: ["Voice"]),
  ],
  dependencies: [
    .package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.9.0"),
    .package(url: "https://github.com/pointfreeco/swift-custom-dump", from: "1.3.0"),
    .package(url: "https://github.com/pointfreeco/swift-clocks", from: "1.0.0"),
  ],
  targets: [
    .target(name: "CommandLanguage"),
    .target(
      name: "Engine",
      dependencies: [
        "CommandLanguage",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .target(
      name: "Backends",
      dependencies: [
        "Engine",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .target(
      name: "Client",
      dependencies: [
        "CommandLanguage",
        "Engine",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .target(
      name: "Voice",
      dependencies: [
        "CommandLanguage",
        "Engine",
      ]
    ),
    .executableTarget(
      name: "Freefall",
      dependencies: [
        "FreefallUI"
      ]
    ),
    .target(
      name: "FreefallUI",
      dependencies: [
        "Backends",
        "Client",
        "CommandLanguage",
        "Engine",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "CommandLanguageTests",
      dependencies: [
        "CommandLanguage",
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),
    .testTarget(
      name: "EngineTests",
      dependencies: [
        "Engine",
        "Backends",
        .product(name: "Clocks", package: "swift-clocks"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "BackendsTests",
      dependencies: [
        "Backends",
        .product(name: "Clocks", package: "swift-clocks"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "ClientTests",
      dependencies: [
        "Client",
        "Backends",
        .product(name: "Clocks", package: "swift-clocks"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "VoiceTests",
      dependencies: [
        "Voice",
        .product(name: "Clocks", package: "swift-clocks"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ]
    ),
    .testTarget(
      name: "FreefallUITests",
      dependencies: [
        "FreefallUI",
        .product(name: "Clocks", package: "swift-clocks"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
      ]
    ),
  ],
  swiftLanguageModes: [.v6]
)
