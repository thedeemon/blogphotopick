// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "PhotoPick",
    dependencies: [
        //.package(path: "../swift-adwaita")
        .package(url: "https://github.com/makoni/swift-adwaita.git", branch: "main")
    ],
    targets: [
        .systemLibrary(name: "CVips", pkgConfig: "vips"),
        .executableTarget(
            name: "PhotoPick",
            dependencies: ["CVips", .product(name: "Adwaita", package: "swift-adwaita")],
            resources: [.copy("help.txt")]
        ),
        .testTarget(name: "PhotoPickTests", dependencies: ["PhotoPick"])
    ]
)
