// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LinkDisplay",
    platforms: [.macOS(.v13)],
    targets: [
        // macOS の非公開クラス CGVirtualDisplay を Swift から使うためのヘッダだけのターゲット
        .target(
            name: "CGVirtualDisplayBridge",
            path: "Sources/CGVirtualDisplayBridge",
            linkerSettings: [.linkedFramework("CoreGraphics")]
        ),
        .executableTarget(
            name: "LinkDisplay",
            dependencies: ["CGVirtualDisplayBridge"],
            path: "Sources/LinkDisplay",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Network"),
                .linkedFramework("SystemConfiguration"),
            ]
        ),
    ]
)
