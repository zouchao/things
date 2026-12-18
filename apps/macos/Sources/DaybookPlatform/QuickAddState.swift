// 快速添加面板的状态机（design.md §4.5）。纯 Swift，不依赖 AppKit：面板控制器把
// 显示请求、聚焦、回车、Esc 和核心的返回结果交给它，按返回的动作操作窗口。

import Foundation

public struct QuickAddState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case hidden
        /// 已请求显示，输入框还没成为第一响应者。记下请求时刻用来测"到可输入"的耗时。
        case opening(requestedAt: TimeInterval)
        case editing
        /// 已把标题交给核心，等它返回。期间再按回车不会重复创建。
        case creating
    }

    public enum Effect: Equatable, Sendable {
        case none
        /// 显示面板并聚焦输入框
        case show
        /// 面板已在屏幕上，只需重新聚焦
        case refocus
        case hide
        case create(title: String)
        /// 创建失败：保留输入，显示错误（design.md §2.1"写入失败保留草稿和错误"）
        case showError(String)
    }

    public private(set) var phase: Phase = .hidden

    public init() {}

    public mutating func requestShow(at time: TimeInterval) -> Effect {
        guard phase == .hidden else { return .refocus }
        phase = .opening(requestedAt: time)
        return .show
    }

    /// 输入框成为第一响应者。返回从请求显示到此刻的秒数；不是一次新的显示时返回 nil。
    public mutating func didFocusInput(at time: TimeInterval) -> TimeInterval? {
        guard case .opening(let requestedAt) = phase else { return nil }
        phase = .editing
        return time - requestedAt
    }

    public mutating func submit(_ text: String) -> Effect {
        guard phase == .editing else { return .none }
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            phase = .hidden
            return .hide
        }
        phase = .creating
        return .create(title: title)
    }

    public mutating func didCreate() -> Effect {
        guard phase == .creating else { return .none }
        phase = .hidden
        return .hide
    }

    public mutating func didFailToCreate(message: String) -> Effect {
        guard phase == .creating else { return .none }
        phase = .editing
        return .showError(message)
    }

    public mutating func cancel() -> Effect {
        switch phase {
        case .opening, .editing:
            phase = .hidden
            return .hide
        case .hidden, .creating:
            return .none
        }
    }
}
