// swift-tools-version: 6.0

// Builds the fuzzer glue with the host toolchain, so its unit tests run with `swift test`. The compiler build uses
// CMakeLists.txt instead.

import PackageDescription

let package = Package(
  name: "swiftFuzzing",
  platforms: [.macOS(.v14)],
  dependencies: [
    .package(path: "../../../../../swift-syntax")
  ],
  targets: [
    .target(
      name: "swiftFuzzing",
      dependencies: [
        .product(name: "SwiftParser", package: "swift-syntax"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "_SwiftSyntaxFuzzing", package: "swift-syntax"),
      ],
      path: ".",
      exclude: ["CMakeLists.txt", "Tests"]
    ),
    .testTarget(
      name: "swiftFuzzingTests",
      dependencies: [
        "swiftFuzzing",
        .product(name: "SwiftParser", package: "swift-syntax"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "_SwiftSyntaxFuzzing", package: "swift-syntax"),
      ],
      path: "Tests"
    ),
  ],
  // The CMake build compiles these sources in Swift 5 mode.
  swiftLanguageModes: [.v5]
)
