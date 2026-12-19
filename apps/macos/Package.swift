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
        // 列表数据源契约 TaskStore + 内存模拟端；B2 交付后换成真实核心
        .target(name: "DaybookStore", path: "Sources/DaybookStore"),
        .target(name: "DaybookList", dependencies: ["DaybookStore"], path: "Sources/DaybookList"),
        // 侧边栏与移动弹窗
        .target(name: "DaybookSidebar", dependencies: ["DaybookStore", "DaybookList"], path: "Sources/DaybookSidebar"),
        // B3 手动复核用的演示 App：swift run ListDemo
        .executableTarget(
            name: "ListDemo",
            dependencies: ["DaybookStore", "DaybookList", "DaybookSidebar"],
            path: "Sources/ListDemo"
        ),
        .executableTarget(name: "ListSpike", dependencies: ["DaybookList"], path: "Sources/ListSpike"),
        // 平台服务：快速添加面板、全局快捷键、系统预约通知。可测逻辑是纯 Swift，AppKit 部分只做接线
        .target(name: "DaybookPlatform", path: "Sources/DaybookPlatform"),
        // A1 ③④ 的验证 App，由 scripts/build-app.sh 组装成 DaybookSpike.app
        .executableTarget(
            name: "DaybookSpike",
            dependencies: ["DaybookCore", "DaybookPlatform"],
            path: "Sources/DaybookSpike"
        ),
        .testTarget(
            name: "DaybookPlatformTests",
            dependencies: ["DaybookPlatform", "DaybookCore"],
            path: "Tests/DaybookPlatformTests"
        ),
        .testTarget(name: "DaybookListTests", dependencies: ["DaybookList", "DaybookStore"], path: "Tests/DaybookListTests"),
        .testTarget(name: "DaybookStoreTests", dependencies: ["DaybookStore"], path: "Tests/DaybookStoreTests"),
        .testTarget(
            name: "DaybookSidebarTests",
            dependencies: ["DaybookSidebar", "DaybookList", "DaybookStore"],
            path: "Tests/DaybookSidebarTests"
        ),
        .testTarget(
            name: "DaybookCoreTests",
            dependencies: ["DaybookCore"],
            path: "Tests/DaybookCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
