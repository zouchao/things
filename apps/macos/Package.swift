// swift-tools-version: 6.0
// Errand 的 macOS 部分。Rust 核心以 XCFramework 形式引入，先运行 scripts/build-xcframework.sh。
import PackageDescription

let package = Package(
    name: "Errand",
    platforms: [.macOS(.v13)],
    targets: [
        .binaryTarget(name: "errand_ffiFFI", path: "Generated/ErrandFFI.xcframework"),
        // UniFFI 生成的 Swift 绑定；构建脚本把它放进 Generated/Swift，这里用符号链接引入。
        // 生成代码过不了 Swift 6 严格并发检查（静态 vtable 指针未标 Sendable），
        // 所以只有这个模块用 Swift 5 语言模式，我们自己的模块保持 Swift 6。
        .target(
            name: "ErrandCore",
            dependencies: ["errand_ffiFFI"],
            path: "Sources/ErrandCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // 任务列表：NSTableView + 纯 Swift 的交互模型，A1 验证拖拽、多选、原地展开
        // 列表数据源契约 TaskStore 与界面 DTO；实现在 ErrandCoreStore
        .target(name: "ErrandStore", path: "Sources/ErrandStore"),
        // Symbols/ 链到 docs/things-reference/symbols：Things 官方符号的 SVG（J1），运行时解析成路径来画
        .target(
            name: "ErrandList",
            dependencies: ["ErrandStore", "ErrandCommands"],
            path: "Sources/ErrandList",
            resources: [.copy("Symbols")]
        ),
        // TaskStore 的真实实现：包住 Rust 核心（ErrandCore），回调切回主线程
        .target(name: "ErrandCoreStore", dependencies: ["ErrandCore", "ErrandStore"], path: "Sources/ErrandCoreStore"),
        // 侧边栏与移动弹窗
        .target(name: "ErrandSidebar", dependencies: ["ErrandStore", "ErrandList", "ErrandCommands"], path: "Sources/ErrandSidebar"),
        // B3 手动复核用的演示 App：swift run ListDemo
        .executableTarget(
            name: "ListDemo",
            dependencies: ["ErrandStore", "ErrandCoreStore", "ErrandList", "ErrandSidebar"],
            path: "Sources/ListDemo"
        ),
        // N41 快捷指令与 Siri：AppIntents 的动作、实体与短语。不依赖 ErrandApp（窗口经 IntentPresenting 注入）
        .target(
            name: "ErrandIntents",
            dependencies: ["ErrandCoreStore", "ErrandStore", "ErrandCommands", "ErrandList"],
            path: "Sources/ErrandIntents"
        ),
        // Errand 应用：窗口、菜单、DayClock、快速查找、帮助面板、设置与备份恢复。可测部分在库里，
        // 可执行目标只有 main.swift；scripts/build-app.sh 组装成 Errand.app
        .target(
            name: "ErrandApp",
            dependencies: ["ErrandCoreStore", "ErrandStore", "ErrandList", "ErrandSidebar", "ErrandCommands",
                           "ErrandQuickFind", "ErrandPlatform", "ErrandIntents", "ErrandWidgets"],
            path: "Sources/ErrandApp"
        ),
        .executableTarget(name: "Errand", dependencies: ["ErrandApp"], path: "Sources/Errand"),
        .executableTarget(name: "ListSpike", dependencies: ["ErrandList"], path: "Sources/ListSpike"),
        // 平台服务：快速添加面板、全局快捷键、系统预约通知。可测逻辑是纯 Swift，AppKit 部分只做接线
        // N19：快速添加面板复用卡片的日期行、标签胶囊、清单行（ErrandList）
        .target(name: "ErrandPlatform", dependencies: ["ErrandStore", "ErrandList", "ErrandCommands"], path: "Sources/ErrandPlatform"),
        // 命令分派、菜单、帮助面板与本地化：读核心导出的命令目录（Catalog/ 链到 core/fixtures/commands）
        .target(
            name: "ErrandCommands",
            path: "Sources/ErrandCommands",
            resources: [.copy("Catalog"), .copy("Localization")]
        ),
        // 快速查找与 Type Travel：查询状态机、分组、请求序号；任务结果来自核心的 search
        .target(name: "ErrandQuickFind", dependencies: ["ErrandCommands"], path: "Sources/ErrandQuickFind"),
        // A1 ③④ 的验证 App，由 scripts/build-app.sh 组装成 ErrandSpike.app
        .executableTarget(
            name: "ErrandSpike",
            dependencies: ["ErrandCore", "ErrandPlatform"],
            path: "Sources/ErrandSpike"
        ),
        // N42：桌面小组件。内容（选哪个列表、画几行、计数）是纯逻辑，视图是 SwiftUI；
        // 扩展目标 ErrandWidgetExtension 只有 @main，由 scripts/build-errand-app.sh 组装成 .appex。
        .target(
            name: "ErrandWidgets",
            dependencies: ["ErrandCoreStore", "ErrandStore", "ErrandList", "ErrandCommands"],
            path: "Sources/ErrandWidgets"
        ),
        .executableTarget(
            name: "ErrandWidgetExtension",
            dependencies: ["ErrandWidgets"],
            path: "Sources/ErrandWidgetExtension"
        ),
        // N47：测试专用的公共辅助（RunLoopWait）。以前 ErrandAppTests 和 ErrandListTests 各有一份
        // 字节相同的副本。普通 target（不是 testTarget），只 import AppKit，不依赖任何 Errand 模块；
        // 没有产品引用它，所以不会进 Errand.app。
        .target(name: "ErrandTestSupport", path: "Tests/Support"),
        .testTarget(
            name: "ErrandWidgetsTests",
            dependencies: ["ErrandWidgets", "ErrandCoreStore", "ErrandStore", "ErrandList", "ErrandCommands", "ErrandApp"],
            path: "Tests/ErrandWidgetsTests"
        ),
        .testTarget(
            name: "ErrandPlatformTests",
            dependencies: ["ErrandPlatform", "ErrandCore", "ErrandStore", "ErrandList", "ErrandTestSupport"],
            path: "Tests/ErrandPlatformTests"
        ),
        .testTarget(name: "ErrandCommandsTests", dependencies: ["ErrandCommands"], path: "Tests/ErrandCommandsTests"),
        .testTarget(
            name: "ErrandQuickFindTests",
            dependencies: ["ErrandQuickFind", "ErrandCommands"],
            path: "Tests/ErrandQuickFindTests"
        ),
        // 列表的按键测试经过真实的 CommandRouter + AppCommandHandler（列表自己不再拦截快捷键）
        .testTarget(
            name: "ErrandListTests",
            dependencies: ["ErrandList", "ErrandStore", "ErrandCoreStore", "ErrandCommands", "ErrandApp",
                           "ErrandTestSupport"],
            path: "Tests/ErrandListTests"
        ),
        .testTarget(
            name: "ErrandAppTests",
            dependencies: ["ErrandApp", "ErrandCoreStore", "ErrandStore", "ErrandList", "ErrandSidebar",
                           "ErrandCommands", "ErrandQuickFind", "ErrandCore", "ErrandPlatform", "ErrandIntents",
                           "ErrandWidgets", "ErrandTestSupport"],
            path: "Tests/ErrandAppTests"
        ),
        // N50：ErrandStore 契约（值类型/协议）自己的测试目标。
        .testTarget(name: "ErrandStoreTests", dependencies: ["ErrandStore"], path: "Tests/ErrandStoreTests"),
        .testTarget(
            name: "ErrandCoreStoreTests",
            dependencies: ["ErrandCoreStore", "ErrandStore", "ErrandCore"],
            path: "Tests/ErrandCoreStoreTests"
        ),
        .testTarget(
            name: "ErrandSidebarTests",
            dependencies: ["ErrandSidebar", "ErrandList", "ErrandStore", "ErrandCoreStore", "ErrandCommands",
                           "ErrandTestSupport"],
            path: "Tests/ErrandSidebarTests"
        ),
        .testTarget(
            name: "ErrandIntentsTests",
            dependencies: ["ErrandIntents", "ErrandCoreStore", "ErrandStore", "ErrandCommands", "ErrandList"],
            path: "Tests/ErrandIntentsTests"
        ),
        .testTarget(
            name: "ErrandCoreTests",
            dependencies: ["ErrandCore"],
            path: "Tests/ErrandCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
