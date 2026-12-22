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
    .package(url: "https://github.com/livekit/webrtc-xcframework.git", exact: "150.7871.10"),
    .package(url: "https://github.com/open-telemetry/opentelemetry-swift.git", from: "3.0.0"),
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
    // Session recordings: the recorder, the reader the viewer uses, and replay export.
    .target(
      name: "Diagnostics",
      dependencies: [
        "CommandLanguage",
        "Engine",
      ]
    ),
    // OpenTelemetry traces of sessions (timings and counts only), off unless turned on in Settings.
    .target(
      name: "Telemetry",
      dependencies: [
        "CommandLanguage",
        "Diagnostics",
        "Engine",
        .product(name: "OpenTelemetrySdk", package: "opentelemetry-swift"),
        .product(name: "OpenTelemetryProtocolExporterHTTP", package: "opentelemetry-swift"),
      ]
    ),
    // WebRTC for the app's voice conversations. Kept out of FreefallUI so that test bundles never
    // load the framework.
    .target(
      name: "VoiceWebRTC",
      dependencies: [
        "Engine",
        "Voice",
        .product(name: "LiveKitWebRTC", package: "webrtc-xcframework"),
      ]
    ),
    .executableTarget(
      name: "Freefall",
      dependencies: [
        "FreefallUI",
        "Voice",
        "VoiceWebRTC",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ],
      linkerSettings: [
        // LiveKitWebRTC.framework sits next to the binary in a build folder (`swift run`) and in
        // Contents/Frameworks inside Freefall.app (scripts/bundle.sh).
        .unsafeFlags([
          "-Xlinker", "-rpath", "-Xlinker", "@executable_path",
          "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
        ])
      ]
    ),
    .target(
      name: "FreefallUI",
      dependencies: [
        "Backends",
        "Client",
        "CommandLanguage",
        "Diagnostics",
        "Engine",
        "Telemetry",
        "Voice",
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
      ],
      // Replays exported from session recordings (Details → Recordings → Export as Replay…).
      resources: [.copy("Replays")]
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
      name: "DiagnosticsTests",
      dependencies: [
        "Diagnostics",
        "Backends",
        .product(name: "Clocks", package: "swift-clocks"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "TelemetryTests",
      dependencies: [
        "Telemetry",
        "Diagnostics",
        "Backends",
        .product(name: "OpenTelemetrySdk", package: "opentelemetry-swift"),
        .product(name: "Clocks", package: "swift-clocks"),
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
      name: "VoiceWebRTCTests",
      dependencies: [
        "VoiceWebRTC",
        .product(name: "CustomDump", package: "swift-custom-dump"),
      ],
      linkerSettings: [
        // VoiceWebRTCTests.xctest/Contents/MacOS → the build folder holding LiveKitWebRTC.framework.
        .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@loader_path/../../.."])
      ]
    ),
    .testTarget(
      name: "FreefallUITests",
      dependencies: [
        "FreefallUI",
        "Diagnostics",
        "Telemetry",
        "Voice",
        .product(name: "Clocks", package: "swift-clocks"),
        .product(name: "CustomDump", package: "swift-custom-dump"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
      ]
    ),
  ],
  swiftLanguageModes: [.v6]
)
