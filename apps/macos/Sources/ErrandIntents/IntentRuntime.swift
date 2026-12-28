// N41：快捷指令动作运行时。AppIntents 的动作是 Sendable 结构体，由系统在任意时刻构造并调用 perform()，
// 拿不到应用的实例；这里放一个主线程上的入口，应用启动时把数据源和窗口装进来。
//
// 应用没在运行时系统会把它拉起来跑动作：那次启动不能把窗口摆到用户面前（见 ErrandApplication 的
// launchPresentationDelay）。动作开始时记一笔，启动窗口的那一步据此让路。

import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import Foundation

/// 动作失败：文案跟界面同一张表（`intent.error.*`），Shortcuts 直接显示。
public struct IntentFailure: LocalizedError, Equatable {
    public let code: String
    public let detail: String

    public init(_ code: String, _ detail: String = "") {
        self.code = code
        self.detail = detail
    }

    public var errorDescription: String? {
        let text = L10n["intent.error.\(code)"]
        let base = text == "intent.error.\(code)" ? L10n["intent.error.unknown"] : text
        return detail.isEmpty ? base : "\(base) \(detail)"
    }
}

/// 快速添加面板的预填（Create To-Do with Quick Entry）。不依赖 ErrandPlatform：应用层把它变成 QuickAddDraft。
public struct IntentQuickEntry: Equatable, Sendable {
    public var title: String
    public var notes: String
    public var when: When?
    public var reminder: String?
    public var deadline: LocalDay?
    /// 已有标签的 ID。
    public var tags: [String]
    public var checklist: [String]
    /// 目的清单（项目、领域、分组标题）的 ID；nil 是收件箱。
    public var list: String?
    /// `list` 是分组标题时它所在的项目（面板的目的地按钮要项目才认）。
    public var listProject: String?

    public init(title: String = "", notes: String = "", when: When? = nil, reminder: String? = nil,
                deadline: LocalDay? = nil, tags: [String] = [], checklist: [String] = [], list: String? = nil,
                listProject: String? = nil) {
        self.title = title
        self.notes = notes
        self.when = when
        self.reminder = reminder
        self.deadline = deadline
        self.tags = tags
        self.checklist = checklist
        self.list = list
        self.listProject = listProject
    }
}

/// 需要界面才能完成的动作交给它（Open List、Show Items、Get Selected Items、Quick Entry）。
/// 实现在 ErrandApp（活动窗口）；测试用替身。没有界面时（后台跑且动作不需要窗口）为 nil。
@MainActor
public protocol IntentPresenting: AnyObject {
    func presentList(_ view: ViewID, tags: [String])
    func presentItem(_ id: TaskID)
    /// 几项一起显示（N44，Things 的 Show Items 传多项）：特殊列表，按给定顺序。
    func presentItems(_ ids: [TaskID])
    var selectedItems: [TaskID] { get }
    func presentQuickEntry(_ draft: IntentQuickEntry)
}

/// 本进程里动作的活动。记在进程上而不是某一个运行时实例上：应用装运行时（launch）之前动作可能已经
/// 在等它了，装好之后立刻开始，启动摆窗口那一步要看得见这笔活动。
@MainActor
public enum IntentActivity {
    public private(set) static var running = 0
    public private(set) static var hasRun = false

    static func begin() {
        running += 1
        hasRun = true
    }

    static func end() { running = max(0, running - 1) }

    /// 这次启动是不是只为跑动作。
    public static var isBackgroundRun: Bool { running > 0 || hasRun }

    /// 测试之间清干净。
    public static func reset() {
        running = 0
        hasRun = false
    }
}

@MainActor
public final class ErrandIntentRuntime {
    /// 应用启动时装配；测试直接换成临时库上的那一份。
    public static var shared: ErrandIntentRuntime?

    public let library: IntentLibrary
    /// 强引用：接线只在启动时建一次，动作可能很久以后才跑（它自己弱引用应用，不成环）。
    public var presenter: (any IntentPresenting)?
    public init(store: CoreTaskStore, presenter: (any IntentPresenting)? = nil) {
        library = IntentLibrary(store: store)
        self.presenter = presenter
    }

    public func begin() { IntentActivity.begin() }
    public func end() { IntentActivity.end() }

    /// 这次启动是不是只为跑动作：窗口不要摆出来。
    public var isBackgroundRun: Bool { IntentActivity.isBackgroundRun }

    /// 等应用把运行时装好（系统为了跑动作冷启动应用时，perform 可能比 didFinishLaunching 早到）。
    /// `poll` 是每次等待的间隔，测试给 0；超过 `timeout` 还没有就报错，不无限等。
    public static func acquire(timeout: TimeInterval = 15, poll: TimeInterval = 0.05) async throws -> ErrandIntentRuntime {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let ready = await MainActor.run(body: { shared }) { return ready }
            if Date() >= deadline { throw IntentFailure("not_running") }
            try? await Task.sleep(nanoseconds: UInt64(max(poll, 0.001) * 1_000_000_000))
        }
    }

    /// 动作的公共外壳：等运行时、记一笔、切到主线程干活、结束再记一笔。
    public static func run<T: Sendable>(_ work: @MainActor (ErrandIntentRuntime) throws -> T) async throws -> T {
        let runtime = try await acquire()
        return try await MainActor.run {
            runtime.begin()
            defer { runtime.end() }
            return try work(runtime)
        }
    }
}

/// 「问问 Siri」（N41）。Things 3.24.1 在右键菜单里加了 Ask Siri，但支持文章、发布说明和博客都没写
/// 点了以后做什么；OS 27 的「带着这一项去问 Siri」没有公开 API（AppIntents 里没有 Siri 入口，
/// AppKit 里也没有）。Errand 做能公开做到的那一半：把这些项的「显示」动作捐给 Siri，
/// Siri 建议和 Spotlight 里就会出现它们。捐赠的闭包可以换掉，测试不碰系统。
@MainActor
public enum SiriDonation {
    public static var donate: ([ErrandItem]) -> Void = { items in
        let intent = ShowItemsIntent()
        intent.items = items
        Task { _ = try? await intent.donate() }
    }

    public static func askSiri(about ids: [String]) {
        guard let library = ErrandIntentRuntime.shared?.library else { return }
        let items = ids.compactMap { try? library.item($0) }
        guard !items.isEmpty else { return }
        donate(items)
    }
}
