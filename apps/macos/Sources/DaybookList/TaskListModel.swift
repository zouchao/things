// 任务列表的交互模型：行顺序、原地展开、拖拽排序。纯 Swift，不依赖 AppKit，方便单测；
// NSTableView 的数据源和代理只读写这个模型。

import Foundation

/// 一次移动的结果，交给核心的 `move` 命令。界面只传相邻行 ID，不计算排序值（design.md §3）。
public struct MoveResult: Equatable, Sendable {
    /// 被移动的行，按移动后的列表顺序。
    public let ids: [String]
    /// 移动后紧挨在这批行之前的行；移到顶部时为 nil。
    public let after: String?
    /// 移动后紧挨在这批行之后的行；移到底部时为 nil。
    public let before: String?

    public init(ids: [String], before: String?, after: String?) {
        self.ids = ids
        self.before = before
        self.after = after
    }
}

public struct TaskListModel: Sendable {
    public struct Row: Equatable, Sendable {
        public let id: String
        public var title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// 折叠行高（ui-design.md §4.3）。
    public static let rowHeight: CGFloat = 32
    /// 展开卡片的高度。A1 只验证展开动画和焦点，卡片内容在 B3 完善。
    public static let expandedHeight: CGFloat = 140

    public private(set) var rows: [Row]
    /// 同一时间只有一行展开（ui-design.md §5.2）。
    public private(set) var expandedID: String?

    public init(rows: [Row]) {
        self.rows = rows
    }

    public func height(ofRowAt index: Int) -> CGFloat {
        rows[index].id == expandedID ? Self.expandedHeight : Self.rowHeight
    }

    public mutating func expand(_ id: String) {
        expandedID = id
    }

    public mutating func collapse() {
        expandedID = nil
    }

    /// 把 `ids` 移到 `toIndex`（NSTableView 的放置位置：目标行之前的下标，可以等于行数）。
    /// 多选不连续时，被移动的行保持它们在原列表里的相对顺序。
    @discardableResult
    public mutating func move(ids: [String], toIndex: Int) -> MoveResult {
        let moving = Set(ids)
        let movedRows = rows.filter { moving.contains($0.id) }
        // 放置位置之前有几行要被搬走，插入点就要往前挪几格
        let shift = rows.prefix(toIndex).filter { moving.contains($0.id) }.count
        var remaining = rows.filter { !moving.contains($0.id) }
        let insertAt = toIndex - shift
        remaining.insert(contentsOf: movedRows, at: insertAt)
        rows = remaining

        let after = insertAt > 0 ? rows[insertAt - 1].id : nil
        let end = insertAt + movedRows.count
        let before = end < rows.count ? rows[end].id : nil
        return MoveResult(ids: movedRows.map(\.id), before: before, after: after)
    }
}
