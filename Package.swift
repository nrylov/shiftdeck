// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Shiftdeck",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ShiftdeckGUI", targets: ["ShiftGUI"]),
        .executable(name: "shiftdeck", targets: ["ShiftCLI"])
    ],
    dependencies: [.package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.6.0")],
    targets: [
        .target(name: "ShiftCore"),
        .executableTarget(name: "ShiftGUI", dependencies: ["ShiftCore", .product(name: "Markdown", package: "swift-markdown")]),
        .executableTarget(name: "ShiftCLI", dependencies: ["ShiftCore"]),
        .executableTarget(name: "ShiftCheck", dependencies: ["ShiftCore"])
    ]
)
