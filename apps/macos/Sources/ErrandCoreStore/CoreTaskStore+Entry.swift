// C2 的数据源入口（追加在 CoreTaskStore 上）：快速添加、Jump Start 输入框、多行粘贴、日期预览、
// `errand://` 外部入口与 CLI 的本地 socket。解析与规则都在核心（nlp_date、quick_entry），
// 这里只做类型转换：四个入口调同一个核心函数，所以同一输入得到同样的任务（C2 退出条件）。

import ErrandCore
import ErrandStore
import Foundation

/// 核心对一段输入的日期解析（预览用）。范围按 UTF-16，可以直接用在 NSString / NSAttributedString 上。
public struct DatePreview: Equatable, Sendable {
    /// 去掉识别片段后的标题。
    public let title: String
    /// 识别出的 When；没识别出为 nil。`.anytime` 只在 Jump Start 里出现（"随时"、"anytime"）。
    public let when: When?
    public let reminderTime: String?
    public let spans: [NSRange]
    /// 写法像日期但不存在（2 月 30 日，UX10）。
    public let rejected: [NSRange]
}

/// `errand://` 的结果。
public enum URLOutcome: Equatable, Sendable {
    case created(TaskID)
    case showItem(TaskID)
    case showView(ViewID)
}

/// 应用持有的 CLI socket；`stop` 或释放时关闭并删除 socket 文件。
public final class IPCServerHandle: @unchecked Sendable {
    private let server: IpcServer

    init(_ server: IpcServer) { self.server = server }

    public func stop() { server.stop() }
}

extension CoreTaskStore: DateEntering {}

public extension CoreTaskStore {
    /// 快速添加：标题里的自然语言日期和时间由核心识别；`ignored` 是用户撤回的识别片段（按纯文本保存）。
    /// 没识别出日期时放进收件箱。返回新任务 ID。
    /// `list` 是快速添加里在移动菜单选的项目、领域或分组标题的 ID（I2）；nil 是收件箱（有日期时按日期）。
    /// N19：面板里明确选的 `when`（`reminder` 是它的提醒）、`deadline`、已有标签 `tags`（ID）、新标签名 `newTags`
    /// 和清单项 `checklist` 一起交给核心的同一个命令：一次撤销。明确选了 `when` 时标题按原文保存，不再识别。
    @discardableResult
    func quickEntry(title: String, notes: String = "", ignored: [String] = [], list: String? = nil,
                    when: When? = nil, reminder: String? = nil, deadline: LocalDay? = nil,
                    tags: [String] = [], newTags: [String] = [], checklist: [String] = []) throws -> TaskID {
        let outcome = try Self.wrap {
            try core.execute(command: .quickEntry(title: title, notes: notes, when: when.map { Self.whenText($0, reminder: reminder) },
                                                  deadline: deadline?.description, list: list, parseTitle: when == nil,
                                                  ignored: ignored, tags: tags, newTags: newTags, checklist: checklist),
                             expected: [])
        }
        guard let id = outcome.createdId else { throw StoreError(code: "unchanged", message: "blank to-do was not stored") }
        return id
    }

    /// 选好的 When 写成核心 `parse_when` 认的文字：「2026-12-25 20:00」「tonight 20:00」「someday」。
    /// 今天的日期写成那一天（核心按它的今天判断是不是今天）。
    static func whenText(_ when: When, reminder: String?) -> String {
        let day: String = switch when {
        case .on(_, true): "tonight"
        case .on(let d, false): d.description
        case .someday: "someday"
        case .anytime, .inbox: "anytime"
        }
        return [day, reminder].compactMap { $0 }.joined(separator: " ")
    }

    /// 列表中粘贴多行（T26 前半句）：每行一个任务，去掉列表符号，归属 `view`；有 `after` 时依次放在它下面。
    /// 一个命令、一个撤销组。没有可建的行时返回空数组、不进撤销栈。
    @discardableResult
    func paste(_ text: String, in view: ViewID, after: TaskID?) throws -> [TaskID] {
        guard view.allowsCreate else { throw StoreError.invalid("cannot paste into \(view)") }
        let outcome = try Self.wrap {
            try core.execute(command: .createTodos(text: text, target: try createTarget(view), after: Self.neighbour(after)), expected: [])
        }
        return outcome.unchanged ? [] : outcome.change.ids
    }

    /// 任务的提醒时刻（`HH:MM`）。TaskRow 没有这个字段（B3 的契约），快速添加和 Jump Start 的结果要用。
    func reminderTime(of id: TaskID) throws -> String? {
        try Self.wrap { try core.item(id: id) }.reminderTime
    }

    /// 按核心时钟的今天解析输入，只读：快速添加和 Jump Start 边输入边预览。
    func parseDate(_ text: String, ignored: [String] = []) throws -> DatePreview {
        let p = try Self.wrap { try core.parseDate(text: text, ignored: ignored) }
        let today = self.today
        let when: When? = p.when.flatMap { Self.when($0, today: today) }
        let range = { (s: FfiSpan) in NSRange(location: Int(s.start), length: Int(s.end - s.start)) }
        return DatePreview(title: p.title, when: when, reminderTime: p.reminderTime,
                           spans: p.spans.map(range), rejected: p.rejected.map(range))
    }

    /// When / 截止日输入框的候选（I3）。日月的先后跟着系统的区域设置（「10-3」在日在前的区域里是 3 月 10 日）。
    func dateCandidates(_ text: String, deadline: Bool) -> [DateCandidate] {
        let list = (try? Self.wrap {
            try core.parseDateCandidates(text: text, mode: deadline ? .deadline : .when, dayFirst: Self.dayFirst)
        }) ?? []
        let today = self.today
        return list.compactMap { c in
            guard let when = Self.when(c.when, today: today) else { return nil }
            let label = Self.label(c.label)
            return DateCandidate(when: when, time: c.time, label: label, text: c.text, timeIgnored: c.timeIgnored)
        }
    }

    // MARK: FFI 枚举 → DTO（N58 3b）：穷尽 switch，绑定加变体这里就编译报错。

    /// 日子仍是 `YYYY-MM-DD` 字符串（设计边界）；解析不出来时照旧退回 nil（预览）/ 丢掉这条候选。
    static func when(_ w: FfiParsedWhen, today: LocalDay) -> When? {
        switch w {
        case .on(let date): LocalDay(date).map { .on($0, evening: false) }
        case .evening: .on(today, evening: true)
        case .someday: .someday
        case .anytime: .anytime
        }
    }

    static func label(_ l: FfiCandidateLabel) -> DateCandidate.Label {
        switch l {
        case .today: .today
        case .tomorrow: .tomorrow
        case .evening: .evening
        case .someday: .someday
        case .anytime: .anytime
        case .date: .date
        case .offset(let count, let unit): .offset(count: Int(count), unit: offsetUnit(unit))
        }
    }

    /// DTO 的 `unit` 仍是字符串（day / week / month / year）：这里是唯一的映射点。
    static func offsetUnit(_ u: FfiOffsetUnit) -> String {
        switch u {
        case .day: "day"
        case .week: "week"
        case .month: "month"
        case .year: "year"
        }
    }

    /// 快速查找里输入的日期打开哪一页（N34）：今天、明天是它们自己的列表；过去的日子和不是日期的字为 nil。
    func dayPage(_ text: String) throws -> ViewID? {
        try Self.wrap { try core.dayPage(text: text, dayFirst: Self.dayFirst) }.flatMap { ViewID(key: $0.view) }
    }

    /// 区域设置里的短日期是不是日在月前（「d/M/y」）。
    static var dayFirst: Bool {
        let pattern = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: .current) ?? "M/d"
        guard let d = pattern.firstIndex(of: "d"), let m = pattern.firstIndex(of: "M") else { return false }
        return d < m
    }

    /// 外部入口。新建需要先打开「允许外部添加」，否则抛 `external_add_disabled`。
    func openURL(_ url: String) throws -> URLOutcome {
        let o = try Self.wrap { try core.openUrl(url: url) }
        // 穷尽 switch（N58）：changed / windows / text 界面没有要做的，行为与类型化前一样——抛 invalid。
        switch o {
        case .created(let id): return .created(id)
        case .showItem(let id): return .showItem(id)
        case .showView(let view):
            guard let view = ViewID(key: view) else { break }
            return .showView(view)
        case .changed, .windows, .text: break
        }
        throw StoreError.invalid("unexpected url outcome \(o)")
    }

    /// 「允许外部添加」（设置 → 集成），默认关闭。
    func setExternalAddAllowed(_ allowed: Bool) throws {
        try Self.wrap { try core.setExternalAddAllowed(allowed: allowed) }
    }

    func externalAddAllowed() throws -> Bool {
        try Self.wrap { try core.externalAddAllowed() }
    }

    /// 在 `socket` 上服务 `errand` 命令行。已有一个 Errand 在服务同一个 socket 时抛 `already_running`。
    /// 请求在后台线程执行，变更由回调桥切回主线程投递。
    /// `deadlineLabel` 是 `errand copy text` 里截止日期前面的字（N37），和「拷贝为纯文本」用同一个。
    func startIPC(socket: URL, deadlineLabel: String) throws -> IPCServerHandle {
        IPCServerHandle(try Self.wrap { try core.startIpc(socket: socket.path, deadlineLabel: deadlineLabel) })
    }

    /// 同上，另外把每个成功请求的结果切回主线程交给 `onOutcome`（C5：`errand show` 和第二个实例
    /// 让应用显示主窗口）。
    func startIPC(socket: URL, deadlineLabel: String,
                  onOutcome: @escaping @MainActor (URLOutcome) -> Void) throws -> IPCServerHandle {
        let observer = OutcomeBridge(onOutcome)
        return IPCServerHandle(try Self.wrap {
            try core.startIpcObserved(socket: socket.path, observer: observer, deadlineLabel: deadlineLabel)
        })
    }
}

/// socket 线程上的回调 → 主线程。
private final class OutcomeBridge: IpcObserver, @unchecked Sendable {
    private let handler: @MainActor (URLOutcome) -> Void

    init(_ handler: @escaping @MainActor (URLOutcome) -> Void) {
        self.handler = handler
    }

    func onOutcome(outcome: FfiUrlOutcome) {
        // 同上：不认识的三种照旧静默丢弃（N58 只换表示，不改语义）。
        let result: URLOutcome? = switch outcome {
        case .created(let id): .created(id)
        case .showItem(let id): .showItem(id)
        case .showView(let view): ViewID(key: view).map { .showView($0) }
        case .changed, .windows, .text: nil
        }
        guard let result else { return }
        let handler = self.handler
        DispatchQueue.main.async { MainActor.assumeIsolated { handler(result) } }
    }
}
