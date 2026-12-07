// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "PhotoPick",
    dependencies: [.package(path: "../swift-adwaita")],
    targets: [
        .systemLibrary(name: "CVips", pkgConfig: "vips"),
        .executableTarget(
            name: "PhotoPick",
            dependencies: ["CVips", .product(name: "Adwaita", package: "swift-adwaita")]
        ),
        .testTarget(name: "PhotoPickTests", dependencies: ["PhotoPick"])
    ]
)
