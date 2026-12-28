// 截图探针（不是测试）：设置 ERRAND_N29_SHOTS=<目录> 才跑。N29，浅色、深色各一张，在和 Errand.app 外观一样的宿主里拍（AppLookHost）：
// errand-projectheader2-1-reminder：今天 + 提醒、截止日（鼠标在上面，有 ×）、标签；分组标题蓝字灰线；
// errand-projectheader2-2-typing：在标签行里输入「旅」，下拉列表是匹配的标签和「新建标签」；
// errand-projectheader2-3-added：··· → 标签…，没有标签的项目标题下面出现一行，占位「标签」；
// errand-goto：菜单栏 显示 › 前往。菜单是真弹出来的（只开一秒左右），拍的是它自己的窗口。
// 窗口放在最后面（orderBack），不抢前台。平时跳过。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ProjectHeaderEditingShotProbe: XCTestCase {
    private func directory() throws -> String {
        let dir = ProcessInfo.processInfo.environment["ERRAND_N29_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_N29_SHOTS=<dir>")
        return dir
    }

    private func pause(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// 拍子窗口（下拉列表、子菜单）时，screencapture 会把它的父窗口一起拍下来。
    private nonisolated static func capture(_ window: Int, to path: String) throws {
        try? FileManager.default.removeItem(atPath: path)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", "\(window)", path]
        try task.run()
        task.waitUntilExit()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
    }

    func testCaptureProjectHeader() throws {
        let dir = try directory()
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.ProjectHeaderEditingShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = Localizer(languages: ["zh-Hans"])
        let today = LocalDay(year: 2026, month: 12, day: 23)
        let store = try CoreTaskStore.inMemory(today: today)
        let filled = try store.createProject("罗马度假", when: .on(today, evening: false))
        try store.setReminder([filled], time: "09:00")
        try store.setDeadline([filled], today.adding(days: 5))
        var tags: [String] = []
        for name in ["出行", "旅行", "旅行社", "摄影"] { tags.append(try store.createTag(name)) }
        try store.editTags([filled], add: [tags[0]], remove: [])
        for (heading, titles) in [("计划", ["借旅行指南", "订机票"]), ("行李", ["防晒霜", "转换插头"])] {
            let h = try store.createHeading(heading, in: filled)
            var last: TaskID?
            for title in titles { last = try store.create(title: title, notes: "", in: .heading(h), after: last) }
        }
        let plain = try store.createProject("Logo 设计", when: .anytime)
        for title in ["收集参考", "画草图"] { _ = try store.create(title: title, notes: "", in: .project(plain), after: nil) }

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 500), display: true)
            window.orderBack(nil)
            let fields = main.headerFields
            func shot(_ step: String) throws {
                pause(0.8)
                let front = fields.tagPanel.isVisible ? fields.tagPanel : window
                try Self.capture(front.windowNumber, to: "\(dir)/errand-projectheader2-\(step)-\(name).png")
            }
            main.show(.project(filled))
            pause(0.3)
            let row = fields.deadlineRow
            row.mouseEntered(with: try XCTUnwrap(NSEvent.mouseEvent(
                with: .mouseMoved, location: row.convert(NSPoint(x: 40, y: 10), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
            try shot("1-reminder")
            fields.beginTagEditing()
            let editor = try XCTUnwrap(fields.tagField.input.field.currentEditor() as? NSTextView)
            editor.insertText("旅", replacementRange: editor.selectedRange())
            try shot("2-typing")
            main.show(.project(plain))
            pause(0.3)
            fields.beginTagEditing()
            try shot("3-added")
            window.close()
        }
    }

    func testCaptureGoTo() throws {
        let dir = try directory()
        // 上面那个测试在宿主里把整个类跑一遍，这里只在宿主里拍。
        guard AppLookHost.isCurrent else { return }
        let app = NSApplication.shared
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["zh-Hans"]))
                .buildMainMenu(appName: "Errand", router: nil)
            let menu = try XCTUnwrap(bar.items.compactMap(\.submenu).first { $0.title == "显示" })
            let index = try XCTUnwrap(menu.items.firstIndex { $0.title == "前往" })
            // 没有路由时系统会把菜单项都置灰。
            for m in [menu, try XCTUnwrap(menu.items[index].submenu)] { m.autoenablesItems = false }
            app.appearance = NSAppearance(named: appearance)
            // 菜单的材质透出后面的东西：垫一个窗口，两种外观才各有各的底色。
            let window = NSWindow(contentRect: NSRect(x: 160, y: 160, width: 460, height: 440), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.orderBack(nil)
            let box = Box(menu)
            let out = "\(dir)/errand-goto-\(name).png"
            // 菜单打开后：↓ 走到「前往」，→ 打开子菜单，拍，关掉。
            let steps: [(Double, @Sendable () -> Void)] = [
                (0.25, { MainActor.assumeIsolated { Self.press(125, times: box.stepsDown(to: index)); Self.press(124, times: 1) } }),
                (0.9, { box.shot = Result { try Self.capture(try XCTUnwrap(Self.frontMenu(), "no open menu"), to: out) } }),
                (1.4, { MainActor.assumeIsolated { box.menu.cancelTracking() } }),
            ]
            let timers = steps.map { delay, step in Timer(timeInterval: delay, repeats: false) { _ in step() } }
            timers.forEach { RunLoop.main.add($0, forMode: .common) }
            menu.popUp(positioning: nil, at: NSPoint(x: 30, y: 410), in: window.contentView)
            timers.forEach { $0.invalidate() }
            try XCTUnwrap(box.shot, "the menu closed too early").get()
            window.close()
            pause(0.5)
        }
        app.appearance = nil
    }

    /// 计时器的闭包是 @Sendable：菜单和结果放在盒子里（只在主线程上用）。
    private final class Box: @unchecked Sendable {
        let menu: NSMenu
        var shot: Result<Void, any Error>?
        init(_ menu: NSMenu) { self.menu = menu }
        func stepsDown(to index: Int) -> Int { menu.items[...index].filter { !$0.isSeparatorItem && $0.isEnabled }.count }
    }

    private static func press(_ key: UInt16, times: Int) {
        let text = String(UnicodeScalar(key == 125 ? NSDownArrowFunctionKey : NSRightArrowFunctionKey)!)
        for _ in 0..<times {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                                            isARepeat: false, keyCode: key) { NSApp.postEvent(event, atStart: false) }
        }
    }

    /// 本进程最前面的菜单窗口（打开的子菜单）。
    private nonisolated static func frontMenu() -> Int? {
        let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.first {
            $0[kCGWindowOwnerPID as String] as? Int32 == ProcessInfo.processInfo.processIdentifier
                && $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow))
        }?[kCGWindowNumber as String] as? Int
    }
}
