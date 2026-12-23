// DayClock 的系统事件来源（design.md §4.2、B2 §8 第 7 条）：核心不起线程，由这里在
// 启动、每分钟、系统唤醒（NSWorkspaceDidWakeNotification）和时区变化时调用 `notify`。

import AppKit
import DaybookStore
import Foundation

@MainActor
public final class DayClockDriver {
    /// 把事件交给核心；返回值供日志和测试（核心报告跨日、补归档、快照）。
    public typealias Sink = @MainActor (SystemEvent) -> Void

    private let sink: Sink
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    public private(set) var isRunning = false

    public init(sink: @escaping Sink) {
        self.sink = sink
    }

    /// 发出 Launch，然后开始每分钟 Tick，并监听唤醒和时区变化。
    public func start(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
                      center: NotificationCenter = .default, interval: TimeInterval = 60) {
        guard !isRunning else { return }
        isRunning = true
        sink(.launch)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sink(.tick) }
        }
        timer.tolerance = min(5, interval / 10)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        observe(workspace, NSWorkspace.didWakeNotification, .wake)
        observe(center, .NSSystemTimeZoneDidChange, .timeZoneChanged)
        // 用户手动改了系统日期时间：按唤醒处理，DayClock 自己判断跨日与回拨。
        observe(center, .NSSystemClockDidChange, .wake)
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        isRunning = false
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ event: SystemEvent) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sink(event) }
        }
        observers.append((center, token))
    }
}
