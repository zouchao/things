// N42：小组件显示哪个列表。Things 的小组件是一个可配置的列表（文章 2803567）：内置列表、自己的
// 项目或领域、Quick Find 列表（有截止日期、所有项目…）、或一个标签；再叠一个标签筛选就是「某列表里
// 带某标签的项」。这里只管选择和它的字符串键（配置的 AppIntent 用它存，深链接也用它）。

import ErrandStore
import Foundation

public struct WidgetSelection: Hashable, Sendable {
    public var view: ViewID
    /// 标签筛选（标签 ID）；nil 是不筛。
    public var tag: String?

    public init(view: ViewID, tag: String? = nil) {
        self.view = view
        self.tag = tag
    }

    /// 新加的小组件默认看今天（Things 的默认也是 Today）。
    public static let standard = WidgetSelection(view: .today)

    /// 存进配置、拼深链接用的键：`today`、`project:p1`、`today#t1`。
    public var key: String { tag.map { "\(view.description)#\($0)" } ?? view.description }

    public init?(key: String) {
        let parts = key.split(separator: "#", maxSplits: 1).map(String.init)
        guard let view = ViewID(key: parts[0]) else { return nil }
        let tag = parts.count == 2 ? parts[1] : nil
        if let tag, tag.isEmpty { return nil }
        self.init(view: view, tag: tag)
    }

    /// 点开小组件（或某一行）去应用里的哪里。`show?id=` 认项目、领域、标签和任务，
    /// 内置列表用 `show?view=`（核心两种写法都认，见 quick_entry.rs 的 built_in_list）。
    public var listURL: URL {
        switch view {
        case .project(let id), .area(let id), .heading(let id), .tag(let id):
            return Self.url("show?id=\(Self.escape(id))")
        default:
            return Self.url("show?view=\(Self.escape(view.description.replacingOccurrences(of: "_", with: "-")))")
        }
    }

    /// 一行点开去应用里定位它。预测行（`模板ID@期次`）没有对应的任务，退回列表。
    public func rowURL(_ id: String) -> URL {
        id.contains("@") ? listURL : Self.url("show?id=\(Self.escape(id))")
    }

    private static func url(_ query: String) -> URL {
        URL(string: "errand://\(query)")!
    }

    private static func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }
}

/// 小组件的尺寸。行数、要不要副标题和计数照 Things 的 Mac 截图
/// （things-widgets-mac-desktop.jpg：小 4 行、中 4 行、大 8 行；只有大的有所属、计数和 ＋）。
public enum WidgetSize: String, CaseIterable, Sendable {
    case small, medium, large

    public var rowLimit: Int { self == .large ? 8 : 4 }

    /// 按天分组的列表（计划、有截止日期）在小尺寸里行首有日期、标题占两行，
    /// Things 的截图里这样只放得下三行（things-widgets-mac-desktop.jpg 的 Upcoming）。
    public func rowLimit(dayGrouped: Bool) -> Int {
        self == .small && dayGrouped ? 3 : rowLimit
    }

    /// 小尺寸整块只有 155 点宽，字号比中、大小一号（Things 的小组件也是）。
    public var titleFont: Double { self == .small ? 13 : 14 }
    public var rowFont: Double { self == .small ? 10.5 : 13 }
    public var metaFont: Double { self == .small ? 9.5 : 11 }
    /// 小尺寸留给字的宽度更少，内边距也小一点。
    public var padding: Double { self == .small ? 12 : 14 }
    public var rowSpacing: Double { self == .small ? 6 : 7 }
    public var showsSubtitles: Bool { self == .large }
    public var showsCounts: Bool { self == .large }
    /// 小尺寸永远没有 ＋（文章 2803567）；Mac 截图里中尺寸也没有。
    public var showsPlusButton: Bool { self == .large }
}
