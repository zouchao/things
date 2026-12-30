// Apple 日历＋Teams 会议合并成一个事件来源（N53）。列表只接一个 provider（TaskListView.calendar），
// 所以合并在这一层做，下游的事件行、灰底块、行高、点击全复用（CalendarRows / CalendarEventView）：
// Teams 会议和 Apple 事件在**同一个**事件块里，靠日历颜色（Teams 紫）区分，不另做一种行。
//
// 三件事：
// - 合并排序/过滤照 CalendarDay.events（全天与跨天续日在前，其余按开始时间；已拒绝/已取消不显示）；
// - 点一行按 calendarID 路由：Teams 会议跳 Teams 的 joinUrl，Apple 事件跳「日历」（Review Focus 5）；
// - 订阅 fan-in：一个父 token 对应两侧的子订阅，取消父 token 就把子订阅都取消（不留悬挂的订阅）。

import ErrandPlatform
import ErrandStore
import Foundation

@MainActor
public final class CombinedEventsProvider: CalendarEventsProviding {
    private let apple: CalendarEventsProviding
    /// nil：这个构建里没有 Teams（列表演示、冒烟测试）。
    private let teams: CalendarEventsProviding?
    /// 父 token → 两侧的子订阅（provider ＋ 它给的 token）。
    private var children: [UInt64: [(provider: CalendarEventsProviding, token: UInt64)]] = [:]
    private var nextToken: UInt64 = 1

    public init(apple: CalendarEventsProviding, teams: CalendarEventsProviding?) {
        self.apple = apple
        self.teams = teams
    }

    /// 两侧只要有一侧开着就算开着（N65：外部页读它；今天／计划不读）。
    public var isEnabled: Bool { sources.contains { $0.isEnabled } }

    private var sources: [CalendarEventsProviding] {
        guard let teams else { return [apple] }
        return [apple, teams]
    }

    public func events(on day: LocalDay) -> [CalendarEvent] {
        let all = sources.flatMap { $0.events(on: day) }
        // 两侧各自已经排过序，合起来还要再排一次（并过滤已拒绝/已取消）。
        return CalendarDay.events(all, on: day)
    }

    public func subscribe(_ handler: @escaping () -> Void) -> UInt64 {
        let token = nextToken
        nextToken += 1
        children[token] = sources.map { source in
            (source, source.subscribe(handler))
        }
        return token
    }

    public func unsubscribe(_ token: UInt64) {
        for child in children[token] ?? [] { child.provider.unsubscribe(child.token) }
        children[token] = nil
    }

    /// 按来源路由：Teams 会议只有 Teams 知道怎么打开（joinUrl），Apple 事件交给日历。
    public func open(_ event: CalendarEvent) {
        if event.calendarID == GraphCalendar.id {
            teams?.open(event)
        } else {
            apple.open(event)
        }
    }

    public func dayListOpened() {
        for source in sources { source.dayListOpened() }
    }
}