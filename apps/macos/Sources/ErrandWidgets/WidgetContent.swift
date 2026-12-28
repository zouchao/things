// N42：小组件画出来的东西。核心算好成员、分组和顺序，这里只把它裁成一块小组件放得下的内容：
// 标题和图标、前几行、整页的计数。视图（ErrandWidgetView）只画，不再做判断。

import ErrandList
import ErrandStore
import Foundation

/// 标题前的图标：Things 的彩色列表符号，标签列表是灰色的标签（官方符号包里没有标签，见报告）。
public enum WidgetIcon: Hashable, Sendable {
    case list(ListIcon)
    case tag
}

/// 行首的小徽章（Things：今晚的月亮、非今天列表里的黄星、重复的循环箭头）。
public enum WidgetBadge: Hashable, Sendable {
    case none, today, evening, repeatTemplate, repeatCopy
}

/// 行右边的截止日：今天到期或已过期用红色（`--deadline-text`），其余灰色。
public struct WidgetDeadline: Hashable, Sendable {
    public let text: String
    public let urgent: Bool

    public init(text: String, urgent: Bool) {
        self.text = text
        self.urgent = urgent
    }
}

public struct WidgetContent: Hashable, Sendable {
    /// 库还没共享过来（应用没跑过）、或副本的结构这个版本读不了。
    public enum State: Hashable, Sendable { case ready, empty, unavailable }

    public struct Row: Hashable, Sendable, Identifiable {
        public let id: String
        public let title: String
        /// 所属项目或领域，只有大尺寸显示。
        public let subtitle: String?
        public let badge: WidgetBadge
        /// 计划、有截止日期这类按天分组的列表：行首的灰字日期（Things 的「Wed」）。
        public let dayPrefix: String?
        public let deadline: WidgetDeadline?
        public let isProject: Bool
        /// 项目行的进度饼（0…1）和右边灰色的未完成数。
        public let progress: Double?
        public let openCount: Int?
        /// 清单进度「2/5」。
        public let checklist: String?
        public let isCompleted: Bool
    }

    public var state: State
    public var title: String
    public var icon: WidgetIcon
    public var rows: [Row]
    /// 整页的行数（不是画出来的那几行）。
    public var totalCount: Int
    /// 整页里今天到期或已过期的未完成项：大标题右边粉色圆圈里的数字。
    public var dueTodayCount: Int
    public var selection: WidgetSelection
    public var size: WidgetSize

    public init(state: State, title: String, icon: WidgetIcon, rows: [Row] = [], totalCount: Int = 0,
                dueTodayCount: Int = 0, selection: WidgetSelection, size: WidgetSize) {
        self.state = state
        self.title = title
        self.icon = icon
        self.rows = rows
        self.totalCount = totalCount
        self.dueTodayCount = dueTodayCount
        self.selection = selection
        self.size = size
    }

    /// 读不到库时画的那一块：照样有标题和图标，正文是一句提示。
    public static func unavailable(_ selection: WidgetSelection, size: WidgetSize) -> WidgetContent {
        WidgetContent(state: .unavailable, title: WidgetContentBuilder.fallbackTitle(selection.view),
                      icon: WidgetContentBuilder.icon(selection.view), selection: selection, size: size)
    }
}
