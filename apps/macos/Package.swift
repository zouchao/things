// swift-tools-version: 6.0
// Daybook 的 macOS 部分。Rust 核心以 XCFramework 形式引入，先运行 scripts/build-xcframework.sh。
import PackageDescription

let package = Package(
    name: "Daybook",
    platforms: [.macOS(.v13)],
    targets: [
        .binaryTarget(name: "daybook_ffiFFI", path: "Generated/DaybookFFI.xcframework"),
        // UniFFI 生成的 Swift 绑定；构建脚本把它放进 Generated/Swift，这里用符号链接引入。
        // 生成代码过不了 Swift 6 严格并发检查（静态 vtable 指针未标 Sendable），
        // 所以只有这个模块用 Swift 5 语言模式，我们自己的模块保持 Swift 6。
        .target(
            name: "DaybookCore",
            dependencies: ["daybook_ffiFFI"],
            path: "Sources/DaybookCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // 任务列表：NSTableView + 纯 Swift 的交互模型，A1 验证拖拽、多选、原地展开
        .target(name: "DaybookList", path: "Sources/DaybookList"),
        .executableTarget(name: "ListSpike", dependencies: ["DaybookList"], path: "Sources/ListSpike"),
        .testTarget(name: "DaybookListTests", dependencies: ["DaybookList"], path: "Tests/DaybookListTests"),
        .testTarget(
            name: "DaybookCoreTests",
            dependencies: ["DaybookCore"],
            path: "Tests/DaybookCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
