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
        // 列表数据源契约 TaskStore 与界面 DTO；实现在 DaybookCoreStore
        .target(name: "DaybookStore", path: "Sources/DaybookStore"),
        // Symbols/ 链到 docs/things-reference/symbols：Things 官方符号的 SVG（J1），运行时解析成路径来画
        .target(
            name: "DaybookList",
            dependencies: ["DaybookStore", "DaybookCommands"],
            path: "Sources/DaybookList",
            resources: [.copy("Symbols")]
        ),
        // TaskStore 的真实实现：包住 Rust 核心（DaybookCore），回调切回主线程
        .target(name: "DaybookCoreStore", dependencies: ["DaybookCore", "DaybookStore"], path: "Sources/DaybookCoreStore"),
        // 侧边栏与移动弹窗
        .target(name: "DaybookSidebar", dependencies: ["DaybookStore", "DaybookList", "DaybookCommands"], path: "Sources/DaybookSidebar"),
        // B3 手动复核用的演示 App：swift run ListDemo
        .executableTarget(
            name: "ListDemo",
            dependencies: ["DaybookStore", "DaybookCoreStore", "DaybookList", "DaybookSidebar"],
            path: "Sources/ListDemo"
        ),
        // Daybook 应用：窗口、菜单、DayClock、快速查找、帮助面板、设置与备份恢复。可测部分在库里，
        // 可执行目标只有 main.swift；scripts/build-app.sh 组装成 Daybook.app
        .target(
            name: "DaybookApp",
            dependencies: ["DaybookCoreStore", "DaybookStore", "DaybookList", "DaybookSidebar", "DaybookCommands",
                           "DaybookQuickFind", "DaybookPlatform"],
            path: "Sources/DaybookApp"
        ),
        .executableTarget(name: "Daybook", dependencies: ["DaybookApp"], path: "Sources/Daybook"),
        .executableTarget(name: "ListSpike", dependencies: ["DaybookList"], path: "Sources/ListSpike"),
        // 平台服务：快速添加面板、全局快捷键、系统预约通知。可测逻辑是纯 Swift，AppKit 部分只做接线
        .target(name: "DaybookPlatform", path: "Sources/DaybookPlatform"),
        // 命令分派、菜单、帮助面板与本地化：读核心导出的命令目录（Catalog/ 链到 core/fixtures/commands）
        .target(
            name: "DaybookCommands",
            path: "Sources/DaybookCommands",
            resources: [.copy("Catalog"), .copy("Localization")]
        ),
        // 快速查找与 Type Travel：查询状态机、分组、请求序号；任务结果来自核心的 search
        .target(name: "DaybookQuickFind", dependencies: ["DaybookCommands"], path: "Sources/DaybookQuickFind"),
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
        .testTarget(name: "DaybookCommandsTests", dependencies: ["DaybookCommands"], path: "Tests/DaybookCommandsTests"),
        .testTarget(
            name: "DaybookQuickFindTests",
            dependencies: ["DaybookQuickFind", "DaybookCommands"],
            path: "Tests/DaybookQuickFindTests"
        ),
        // 列表的按键测试经过真实的 CommandRouter + AppCommandHandler（列表自己不再拦截快捷键）
        .testTarget(
            name: "DaybookListTests",
            dependencies: ["DaybookList", "DaybookStore", "DaybookCoreStore", "DaybookCommands", "DaybookApp"],
            path: "Tests/DaybookListTests"
        ),
        .testTarget(
            name: "DaybookAppTests",
            dependencies: ["DaybookApp", "DaybookCoreStore", "DaybookStore", "DaybookList", "DaybookSidebar",
                           "DaybookCommands", "DaybookQuickFind", "DaybookCore", "DaybookPlatform"],
            path: "Tests/DaybookAppTests"
        ),
        .testTarget(
            name: "DaybookCoreStoreTests",
            dependencies: ["DaybookCoreStore", "DaybookStore", "DaybookCore"],
            path: "Tests/DaybookCoreStoreTests"
        ),
        .testTarget(
            name: "DaybookSidebarTests",
            dependencies: ["DaybookSidebar", "DaybookList", "DaybookStore", "DaybookCoreStore", "DaybookCommands"],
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
