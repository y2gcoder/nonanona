// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "KRWConversion",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [.library(name: "KRWConversion", targets: ["KRWConversion"])],
  targets: [
    .target(name: "KRWConversion"),
    .testTarget(name: "KRWConversionTests", dependencies: ["KRWConversion"]),
  ]
)
