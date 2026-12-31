// N70：使用教程（集成页右上入口 → 文档窗口）。文档里的 CLI 用法、errand:// 动作和参数
// **逐项对着真实实现核对**：命令行照 core/errand-cli/src/args.rs（USAGE ＋ 每个动词真的允许的选项），
// 链接照 core/errand-core/src/quick_entry.rs 的 parse_url（每个动作真的允许的参数），
// 内置列表名照 views.rs／lib.rs；「只有命令行答得了」的两条再用真实核心跑一遍。
// 外部添加那一页归位：只留开关＋说明，monospace 的 cli 示例行搬进教程。
// 全部用内存核心＋假服务＋InMemorySecretStore（N66）：不出网、不碰钥匙串、不碰用户数据。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class UsageGuideTests: XCTestCase {
    private var settings: SettingsWindowController?
    private var localizer: Localizer!
    private var core: CoreTaskStore?

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
    }

    override func tearDown() {
        settings?.usageGuideForTesting?.window?.close()
        settings?.window?.close()
        settings = nil
        core = nil
        super.tearDown()
    }

    @discardableResult
    private func fixture(languages: [String] = ["zh-Hans"]) throws -> SettingsWindowController {
        let defaults = scratchDefaults()
        let localizer = Localizer(languages: languages)
        L10n.current = localizer
        self.localizer = localizer
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 30))
        core = store
        let events = FakeCalendarStore()
        events.access = .granted
        let calendar = CalendarService(events: events, preferences: CalendarPreferences(defaults: defaults))
        calendar.log = { _ in }
        let jira = JiraService(store: FakeJiraStore(), preferences: JiraPreferences(defaults: defaults))
        jira.log = { _ in }
        jira.openURL = { _ in true }
        let teamsStore = FakeTeamsStore()
        let auth = FakeTeamsAuth()
        auth.store = teamsStore
        let teams = TeamsService(store: teamsStore, auth: auth, preferences: TeamsPreferences(defaults: defaults))
        teams.log = { _ in }
        teams.openURL = { _ in true }
        let controller = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                  localizer: localizer,
                                                  quickAdd: QuickAddCoordinator(store: store, localizer: localizer, defaults: defaults),
                                                  calendar: calendar, jira: jira, teams: teams,
                                                  secrets: InMemorySecretStore(), integrationDefaults: defaults)
        settings = controller
        controller.presentIntegrationAddMenu = { _, _ in }
        controller.select(tab: "settings.tab.integrations")
        let window = try XCTUnwrap(controller.window)
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return controller
    }

    private func press(_ button: NSButton) { button.sendAction(button.action, to: button.target) }

    // MARK: 入口：外部添加标题区右侧的「使用教程」（N73：按集成放，不再是页级一个）

    func testTheIntegrationsPageHasAUsageGuideButtonThatOpensTheDocument() throws {
        let settings = try fixture()
        let page = try integrationPage(of: settings)
        let button = try guideButton(in: settings)
        XCTAssertTrue(viewDescendants(page).contains(button), "入口在集成页里")
        XCTAssertEqual(button.title, localizer["settings.integrations.guide"])
        XCTAssertFalse(button.isHidden)
        XCTAssertNotNil(button.window)
        XCTAssertNil(settings.usageGuideForTesting, "还没点，文档窗口没建")
        press(button)
        let guide = try XCTUnwrap(settings.usageGuideForTesting, "点一下就建文档窗口")
        let window = try XCTUnwrap(guide.window)
        XCTAssertTrue(window.isVisible, "文档打开了")
        XCTAssertEqual(window.title, String(format: localizer["settings.integrations.guide.window"], "外部添加"), "标题带集成名（N73）")
        XCTAssertTrue(window.styleMask.contains(.closable), "可关")
        XCTAssertTrue(window.styleMask.contains(.resizable), "文档长了能拉大")
        XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel), "显示它不把应用激活到前台")
    }

    /// 不抢前台：文档只是 orderFront，不 makeKey、不激活应用；设置窗口的 key 状态一点不变。
    func testOpeningTheGuideDoesNotTakeTheKeyWindow() throws {
        let settings = try fixture()
        let before = NSApp.keyWindow
        press(try guideButton(in: settings))
        let guide = try XCTUnwrap(settings.usageGuideForTesting)
        let window = try XCTUnwrap(guide.window)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(window.isKeyWindow, "文档不抢 key")
        XCTAssertIdentical(NSApp.keyWindow, before, "谁的 key 窗口都没变")
    }

    /// 关掉再点：还是同一个窗口控制器（不每次新造一个），并且真的又看得见。
    func testTheGuideClosesAndReopensTheSameWindow() throws {
        let settings = try fixture()
        press(try guideButton(in: settings))
        let first = try XCTUnwrap(settings.usageGuideForTesting)
        let window = try XCTUnwrap(first.window)
        XCTAssertFalse(window.isReleasedWhenClosed, "关了不释放，才复用得起来")
        window.performClose(nil)
        XCTAssertFalse(window.isVisible, "关得掉")
        press(try guideButton(in: settings))
        XCTAssertIdentical(settings.usageGuideForTesting, first, "复用同一个文档窗口")
        XCTAssertTrue(try XCTUnwrap(settings.usageGuideForTesting?.window).isVisible, "再点又打开")
    }

    /// 文档窗口里三节都在，每一行的用法原文和说明都真的画出来了（中文）。
    func testTheDocumentShowsEverySectionAndEveryRow() throws {
        let settings = try fixture()
        press(try guideButton(in: settings))
        let guide = try XCTUnwrap(settings.usageGuideForTesting)
        let sections = guide.sections
        XCTAssertEqual(sections.map(\.id), ["cli", "url", "external"])
        XCTAssertEqual(sections.map(\.title),
                       [localizer["guide.cli.title"], localizer["guide.url.title"], localizer["guide.external.title"]])
        let window = try XCTUnwrap(guide.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let texts = viewDescendants(try XCTUnwrap(window.contentView)).compactMap { ($0 as? NSTextField)?.stringValue }
        for section in sections {
            XCTAssertTrue(texts.contains(section.title), "\(section.id) 的标题露着")
            XCTAssertFalse(section.note.isEmpty, "\(section.id) 有说明")
            XCTAssertTrue(texts.contains { $0.contains(section.note) }, "\(section.id) 的说明露着")
            for row in section.rows {
                XCTAssertTrue(texts.contains(row.syntax), "用法原文露着：\(row.syntax)")
                XCTAssertTrue(texts.contains { $0.contains(row.detail) }, "说明露着：\(row.detail)")
            }
        }
        XCTAssertEqual(guide.rowCount, sections.reduce(0) { $0 + $1.rows.count })
    }

    /// 英文界面：标题、说明都换成英文，用法原文（命令、链接）不翻译。
    func testTheDocumentIsLocalizedInEnglishToo() throws {
        let settings = try fixture(languages: ["en"])
        press(try guideButton(in: settings))
        let guide = try XCTUnwrap(settings.usageGuideForTesting)
        let english = Localizer(languages: ["en"])
        XCTAssertEqual(guide.sections.map(\.title),
                       [english["guide.cli.title"], english["guide.url.title"], english["guide.external.title"]])
        let zhSections = UsageGuide().sections(["cli", "url", "external"], localizer: Localizer(languages: ["zh-Hans"]))
        for (section, chinese) in zip(guide.sections, zhSections) {
            XCTAssertNotEqual(section.title, chinese.title, "\(section.id) 的标题真的换成英文了")
            XCTAssertNotEqual(section.note, chinese.note, "\(section.id) 的说明真的换成英文了")
            for row in section.rows {
                XCTAssertFalse(row.detail.isEmpty)
                XCTAssertNotEqual(row.detail, row.syntax, "说明不是把用法抄一遍")
            }
        }
        // 命令和链接是代码，两种语言里一模一样。
        let zh = UsageGuide().sections(["cli", "url", "external"], localizer: Localizer(languages: ["zh-Hans"]))
        XCTAssertEqual(guide.sections.map { $0.rows.map(\.syntax) }, zh.map { $0.rows.map(\.syntax) })
        // 安全说明复用外部添加那一页的同一份文案。
        let external = try XCTUnwrap(guide.sections.first { $0.id == "external" })
        XCTAssertTrue(external.note.contains(english["settings.external_add.note"]))
    }

    // MARK: 内容核对：命令行照 core/errand-cli/src/args.rs

    /// 教程里的每一条命令行用法，逐字（空白归一后）等于真实 CLI 的 USAGE 行；反过来 USAGE 的每一行也都写到了。
    func testEveryCommandLineMatchesTheRealUsage() throws {
        let source = try Self.coreSource("core/errand-cli/src/args.rs")
        let usage = try Self.between(source, from: "pub const USAGE: &str = \"", to: "\";")
        let real = usage.split(separator: "\n").map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return Self.normalize(trimmed.hasPrefix("usage: ") ? String(trimmed.dropFirst(7)) : trimmed)
        }
        // help 不在 USAGE 里（下面单独核对），其余每一条都要对上。
        let documented = UsageGuide.commands.filter { $0.syntax != "errand help" }.map { Self.normalize($0.syntax) }
        XCTAssertEqual(Set(documented), Set(real), "教程的命令行用法与真实 USAGE 一一对应")
        XCTAssertEqual(Set(documented).count, documented.count, "没有重复的行")
        // help 不在 USAGE 里，但解析器真的认（`help` / `--help` / `-h`）。
        XCTAssertTrue(source.contains("\"help\" | \"--help\" | \"-h\""), "help 的三个写法在真实解析器里")
        XCTAssertTrue(UsageGuide.commands.contains { $0.syntax.hasPrefix("errand help") }, "教程里写了 help")
    }

    /// 每条命令写的选项集合，必须是真实解析器里**某一个动词真的允许**的那一组；
    /// 反过来解析器允许的每一组也都写到了。`--json` 是全局的，由 main.rs 处理。
    func testEveryDocumentedOptionIsOneTheRealParserAccepts() throws {
        let source = try Self.coreSource("core/errand-cli/src/args.rs")
        let block = try Self.between(source, from: "let allowed: &[&str] = match verb.as_str() {", to: "\n    };")
        let arrays = Self.quotedArrays(in: block)
        XCTAssertFalse(arrays.isEmpty, "真的读到了解析器的选项表")
        let real = Set(arrays.map { Set($0) })
        let documented = Set(UsageGuide.commands.map { Set($0.options) })
        XCTAssertEqual(documented, real, "教程写的选项组＝解析器允许的选项组")
        for command in UsageGuide.commands {
            let inSyntax = Self.options(in: command.syntax)
            XCTAssertEqual(Set(command.options), inSyntax.subtracting(UsageGuide.globalOptions),
                           "登记的选项都出现在用法行里：\(command.syntax)")
        }
        XCTAssertEqual(UsageGuide.globalOptions, ["json"], "全局选项只有 --json")
        XCTAssertTrue(source.contains("if a == \"--json\""), "--json 由解析器统一忽略、main.rs 处理")
    }

    /// 教程列的内置列表名＝核心真的认的那些（系统视图 ＋ 特殊列表），一个不多一个不少。
    func testTheDocumentedViewNamesAreTheOnesTheCoreAccepts() throws {
        let views = try Self.coreSource("core/errand-core/src/views.rs")
        let special = try Self.between(views, from: "pub(crate) fn is_special_list(key: &str) -> bool {", to: "\n}")
        let lib = try Self.coreSource("core/errand-core/src/lib.rs")
        let system = try Self.between(lib, from: "pub fn as_str(&self) -> &'static str {", to: "\n    }")
        let names = Set(Self.quotedStrings(in: special) + Self.quotedStrings(in: system))
        XCTAssertEqual(Set(UsageGuide.views), names, "内置列表名与核心一致")
        XCTAssertEqual(UsageGuide.views.count, names.count, "没有重复")
    }

    // MARK: 内容核对：errand:// 照 quick_entry.rs 的 parse_url

    /// 每个动作的参数逐项等于 parse_url 真的允许的那一组；只有命令行答得了的两条在说明里点名。
    func testEveryURLActionAndParameterMatchesTheRealParser() throws {
        let source = try Self.coreSource("core/errand-core/src/quick_entry.rs")
        let block = try Self.between(source, from: "let allowed: &[&str] = match action {", to: "\n    };")
        var real: [String: Set<String>] = [:]
        let pattern = try NSRegularExpression(pattern: "\"([a-z-]+)\"\\s*=>\\s*&\\[([^\\]]*)\\]")
        for match in pattern.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
            let name = String(block[Range(match.range(at: 1), in: block)!])
            let list = String(block[Range(match.range(at: 2), in: block)!])
            real[name] = Set(Self.quotedStrings(in: list))
        }
        XCTAssertGreaterThanOrEqual(real.count, 9, "真的读到了 parse_url 的参数表")
        let documented = Dictionary(uniqueKeysWithValues: UsageGuide.actions.map { ($0.name, Set($0.params)) })
        for (name, params) in documented {
            XCTAssertEqual(params, real[name], "\(name) 的参数与真实解析器一致")
            let action = try XCTUnwrap(UsageGuide.actions.first { $0.name == name })
            XCTAssertTrue(action.syntax.hasPrefix("errand://\(name)"), "用法行就是这个动作")
            for param in params {
                XCTAssertTrue(action.syntax.contains("\(param)=") || action.syntax.contains("\(param) ")
                            || action.syntax.contains("<\(param)>"), "\(name) 的 \(param) 写在用法行里")
            }
        }
        // parse_url 认得、但应用的链接入口答不了的：只有 CLI 的 socket 答它们。
        let cliOnly = Set(real.keys).subtracting(documented.keys)
        XCTAssertEqual(cliOnly, ["windows", "copy"], "只有这两条是命令行专属")
        let note = try XCTUnwrap(UsageGuide().sections(localizer: localizer).first { $0.id == "url" }).note
        for name in cliOnly {
            XCTAssertTrue(note.contains("errand://\(name)"), "说明里点名 errand://\(name) 只有命令行答得了")
        }
    }

    /// 上面那条「只有命令行答得了」不是猜的：真实核心走应用的链接入口就是拒绝这两条。
    func testTheAppURLEntryReallyRefusesWindowsAndCopy() throws {
        _ = try fixture()
        let store = try XCTUnwrap(core)
        for url in ["errand://windows", "errand://copy?as=text&id=inbox"] {
            XCTAssertThrowsError(try store.openURL(url), "\(url) 链接入口答不了")
        }
        // 读操作的链接照样能用（教程里就是这么写的）。
        XCTAssertEqual(try store.openURL("errand://show?view=today"), .showView(.today))
    }

    /// 写操作要先打开「允许外部添加」——教程和那一页的安全说明说的就是这件事。
    func testExternalAddGateIsWhatTheDocumentSays() throws {
        let settings = try fixture()
        let store = try XCTUnwrap(core)
        XCTAssertFalse(try store.externalAddAllowed(), "默认关闭")
        XCTAssertThrowsError(try store.openURL("errand://add?title=x"), "关着时不写")
        try setIntegration("external_add", true, in: settings)
        XCTAssertTrue(try store.externalAddAllowed())
        guard case .created(let id) = try store.openURL("errand://add?title=x") else {
            return XCTFail("开着时应当新建")
        }
        XCTAssertEqual(try store.task(id).title, "x", "标题按原文存（外部入口不解析标题里的日期）")
    }

    /// 旧名字 daybook:// 还认（教程里写了这一条）。
    func testTheLegacySchemeStillWorksAsDocumented() throws {
        _ = try fixture()
        let store = try XCTUnwrap(core)
        XCTAssertEqual(try store.openURL("daybook://show?view=today"), .showView(.today))
    }

    // MARK: 外部添加那一页归位

    func testTheExternalAddPaneKeepsTheNoteAndDropsTheCLILine() throws {
        let settings = try fixture()
        settings.select(tab: "settings.external_add.section")
        settings.window?.contentView?.layoutSubtreeIfNeeded()
        let detail = try integrationDetail(of: settings)
        let document = try XCTUnwrap(detail.documentView)
        let fields = viewDescendants(document).compactMap { $0 as? NSTextField }
        XCTAssertTrue(viewDescendants(document).contains(try XCTUnwrap(settings.integrationPaneTitles["external_add"])), "标题还在")
        XCTAssertTrue(fields.contains { $0.stringValue == localizer["settings.external_add.note"] }, "说明还在")
        XCTAssertFalse(fields.contains { $0.stringValue == localizer["settings.cli"] }, "cli 示例行搬走了")
        XCTAssertFalse(fields.contains { $0.stringValue.contains("errand add") }, "这一页不再摆命令行")
        XCTAssertFalse(fields.contains { $0.font?.fontName.contains("Mono") == true
                                         || $0.font == .monospacedSystemFont(ofSize: 11, weight: .regular) },
                       "这一页没有 monospace 的代码行")
        // 开关行为零变化：拨一下立刻写核心（N69 之后启用仍即时）。
        let store = try XCTUnwrap(core)
        try setIntegration("external_add", true, in: settings)
        XCTAssertTrue(try store.externalAddAllowed(), "即时生效")
        XCTAssertFalse(settings.integrationSaveButton.isEnabled, "启用开关不进暂存")
        try setIntegration("external_add", false, in: settings)
        XCTAssertFalse(try store.externalAddAllowed(), "拨回去也即时")
    }

    /// 教程里那条命令行示例仍在（搬过去不是删掉）。
    func testTheCommandLineExampleMovedIntoTheGuide() throws {
        let settings = try fixture()
        press(try guideButton(in: settings))
        let guide = try XCTUnwrap(settings.usageGuideForTesting)
        let cli = try XCTUnwrap(guide.sections.first { $0.id == "cli" })
        XCTAssertTrue(cli.rows.contains { $0.syntax.contains("errand add") }, "add 的用法在教程里")
        XCTAssertTrue(cli.rows.contains { $0.syntax.contains("--when") }, "--when 写在用法里")
    }

    // MARK: - 读真实源码（只读，不改核心）

    /// 仓库根：这个文件在 <root>/apps/macos/Tests/ErrandAppTests/，往上五层。
    private static func coreSource(_ path: String) throws -> String {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let url = root.appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func between(_ text: String, from: String, to: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: from), "源码里找不到 `\(from)`——实现变了，文档要跟着核对")
        let rest = text[start.upperBound...]
        let end = try XCTUnwrap(rest.range(of: to), "源码里找不到 `\(to)`")
        return String(rest[..<end.lowerBound])
    }

    private static func quotedStrings(in text: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: "\"([^\"]*)\"")
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).map {
            String(text[Range($0.range(at: 1), in: text)!])
        }
    }

    /// 源码里每个 `&["a", "b"]` 数组的内容。
    private static func quotedArrays(in text: String) -> [[String]] {
        let pattern = try! NSRegularExpression(pattern: "&\\[([^\\]]*)\\]")
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).map {
            quotedStrings(in: String(text[Range($0.range(at: 1), in: text)!]))
        }
    }

    /// 用法行里的 `--name`（含 `--name=value` 写法）。
    private static func options(in syntax: String) -> Set<String> {
        let pattern = try! NSRegularExpression(pattern: "--([a-z]+)")
        return Set(pattern.matches(in: syntax, range: NSRange(syntax.startIndex..., in: syntax)).map {
            String(syntax[Range($0.range(at: 1), in: syntax)!])
        })
    }

    private static func normalize(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}