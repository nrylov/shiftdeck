// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Shiftdeck",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ShiftdeckGUI", targets: ["ShiftGUI"]),
        .executable(name: "shiftdeck", targets: ["ShiftCLI"])
    ],
    targets: [
        .target(name: "ShiftCore"),
        .executableTarget(name: "ShiftGUI", dependencies: ["ShiftCore"]),
        .executableTarget(name: "ShiftCLI", dependencies: ["ShiftCore"]),
        .executableTarget(name: "ShiftCheck", dependencies: ["ShiftCore"])
    ]
)
