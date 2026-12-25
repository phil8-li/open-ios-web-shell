// swift-tools-version: 6.0
import PackageDescription

/// Only the tests of the example. The app itself is made by `project.yml`.
let package = Package(
  name: "AdaptiveApp",
  platforms: [.iOS(.v16), .macOS(.v13)],
  dependencies: [.package(name: "WebShell", path: "../..")],
  targets: [
    .testTarget(
      name: "AdaptiveAppTests",
      dependencies: [.product(name: "WebShell", package: "WebShell")],
      path: "Swift", sources: ["Host", "Tests"])
  ]
)
