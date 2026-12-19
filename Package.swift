// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MP3Cutter",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MP3Cutter", targets: ["MP3CutterApp"])
    ],
    targets: [
        // LAME 4.0 sources, vendored by Scripts/fetch-lame.sh
        .target(
            name: "CLame",
            path: "Sources/CLame",
            publicHeadersPath: "include",
            cSettings: [
                .define("HAVE_CONFIG_H", to: "1"),
                .headerSearchPath("."),
                .headerSearchPath("libmp3lame")
            ]
        ),
        .target(
            name: "MP3CutterCore",
            dependencies: ["CLame"],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox")
            ]
        ),
        .executableTarget(
            name: "MP3CutterApp",
            dependencies: ["MP3CutterCore"]
        ),
        .testTarget(
            name: "MP3CutterCoreTests",
            dependencies: ["MP3CutterCore"]
        )
    ],
    swiftLanguageModes: [.v6]
)
