// 截图探针（不是测试）：设置 DAYBOOK_L2_SHOTS=<目录> 才跑。L2，对照 project-completed-mac-dark.png：
// 1. 完成的项目：标题前蓝色实心勾，它的任务都打了勾，侧边栏那一行是灰色的勾（还没入日志）；
// 2. 领域标题 ··· 的菜单内容（标签…、重命名、删除领域…）旁边的领域页面；
// 3. 复制出来的模板项目（留在某天，带分组和任务）。
// 浅色、深色各一张。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList

@MainActor
final class AreasProjectsShotProbe: XCTestCase {
    private func image(of view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testCaptureAreasAndProjects() throws {
        let dir = ProcessInfo.processInfo.environment["DAYBOOK_L2_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set DAYBOOK_L2_SHOTS=<dir>")
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 22)
        let store = try CoreTaskStore.inMemory(today: today)
        let side = try store.createArea("Side")
        let share = try store.createProject("《Go 夜读》分享 things 3", area: side)
        for title in ["检查一下 b 站，youtube 视频是否上传", "3.12 号晚 8 点分享", "今天分享前关掉其他无关 app",
                      "和杨文确定在哪里分享", "在 RR 中完成大纲", "确定 things 分享时间，并告知杨文"] {
            let t = try store.create(title: title, notes: "", in: .project(share), after: nil)
            try store.setWhen([t], .on(today, evening: false))
        }
        try store.close([share], .completed, remaining: .completeAll)
        let templates = try store.createArea("Project templates")
        let tag = try store.createTag("Template")
        let onboard = try store.createProject("新同事入职", area: templates, when: .someday)
        try store.editTags([onboard], add: [tag], remove: [])
        let day1 = try store.createHeading("第一天", in: onboard)
        _ = try store.create(title: "开账号", notes: "邮箱、VPN", in: .project(onboard), after: nil)
        let intro = try store.create(title: "介绍团队", notes: "", in: .project(onboard), after: nil)
        try store.move([intro], toHeading: day1)
        let copy = try store.duplicateProject(onboard)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: UserDefaults(suiteName: "shot.\(UUID())")!, frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 620), display: true)
            window.orderBack(nil)
            let frame = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
            for (n, view) in [("1-project-completed", ViewID.project(share)), ("2-area", .area(templates)),
                              ("3-duplicated-template", .project(copy))] {
                main.show(view)
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                try XCTUnwrap(image(of: frame).representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: "\(dir)/daybook-l2-\(n)-\(name).png"))
            }
            window.close()
        }
    }
}
