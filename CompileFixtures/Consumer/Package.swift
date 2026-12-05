// swift-tools-version: 6.3

import Foundation
import PackageDescription

let environment = ProcessInfo.processInfo.environment
let packagePath = environment["RADIOKIT_PACKAGE_PATH"] ?? "../.."
let dependency: Package.Dependency
if let version = environment["RADIOKIT_PACKAGE_VERSION"], !version.isEmpty {
  dependency = .package(url: URL(fileURLWithPath: packagePath, isDirectory: true).absoluteString, exact: Version(stringLiteral: version))
} else {
  dependency = .package(name: "RadioKit", path: packagePath)
}

let package = Package(
  name: "RadioKitConsumer",
  platforms: [.macOS(.v14)],
  dependencies: [
    dependency,
  ],
  targets: [
    .executableTarget(
      name: "RadioKitConsumer",
      dependencies: [.product(name: "RadioKit", package: "RadioKit")]
    ),
  ]
)
