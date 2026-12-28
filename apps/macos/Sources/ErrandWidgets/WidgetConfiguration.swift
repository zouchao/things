// N42：小组件的配置（Things 文章 2803567 的「Customize widgets」）：选一个列表（内置列表、自己的
// 项目或领域、Quick Find 列表、一个标签），再叠一个标签筛选，加上 ＋ 按钮的三个选择。
// 选项从共享容器里的那份库读；读不到时至少还有内置列表。
//
// AppIntents 的 @Parameter 标题必须是编译期字面量，所以这几句走扩展自己的 Localizable.strings
// （Strings/{en,zh-Hans}.lproj，构建脚本拷进 .appex）；小组件正文的文案仍走应用的 L10n 资源表。
// 配置式小组件（AppIntentConfiguration）要 macOS 14，扩展的 LSMinimumSystemVersion 也是 14.0。

import AppIntents
import ErrandCommands
import ErrandStore
import Foundation
import WidgetKit

/// 列表选项。`id` 就是列表键（`today`、`project:p1`、`tag:t1`）。
@available(macOS 14.0, *)
public struct WidgetListEntity: AppEntity {
    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "List")
    public static let defaultQuery = WidgetListQuery()

    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    public init(_ choice: WidgetChoice) { self.init(id: choice.key, title: choice.title) }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    public static let today = WidgetListEntity(id: ViewID.today.description, title: "Today")
}

@available(macOS 14.0, *)
public struct WidgetListQuery: EntityQuery {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [WidgetListEntity] {
        let all = await MainActor.run { WidgetLibrary.shared().choices().lists }
        let known = Dictionary(uniqueKeysWithValues: all.map { ($0.key, WidgetListEntity($0)) })
        // 项目、领域被删掉以后配置里还留着它的键：给一个能认出来的占位，不让配置面板空掉。
        return identifiers.map { known[$0] ?? WidgetListEntity(id: $0, title: $0) }
    }

    public func suggestedEntities() async throws -> [WidgetListEntity] {
        await MainActor.run { WidgetLibrary.shared().choices().lists.map(WidgetListEntity.init) }
    }

    public func defaultResult() async -> WidgetListEntity? { .today }
}

/// 标签筛选选项。`noFilter` 是不筛（id 为空串）。
@available(macOS 14.0, *)
public struct WidgetTagEntity: AppEntity {
    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Tag")
    public static let defaultQuery = WidgetTagQuery()

    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    public static let noFilter = WidgetTagEntity(id: "", title: "No filter")
}

@available(macOS 14.0, *)
public struct WidgetTagQuery: EntityQuery {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [WidgetTagEntity] {
        let tags = await MainActor.run { WidgetLibrary.shared().choices().tags }
        let known = Dictionary(uniqueKeysWithValues: tags.map { ($0.key, WidgetTagEntity(id: $0.key, title: $0.title)) })
        return identifiers.map { known[$0] ?? WidgetTagEntity(id: $0, title: $0) }
    }

    public func suggestedEntities() async throws -> [WidgetTagEntity] {
        await MainActor.run {
            [.noFilter] + WidgetLibrary.shared().choices().tags.map { WidgetTagEntity(id: $0.key, title: $0.title) }
        }
    }

    public func defaultResult() async -> WidgetTagEntity? { .noFilter }
}

/// ＋ 按钮的三个选择（Things：藏起来 / 收件箱（蓝） / 当前列表（灰））。
@available(macOS 14.0, *)
public enum WidgetPlusChoice: String, AppEnum {
    case hidden, inbox, list

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Plus Button")

    public static let caseDisplayRepresentations: [WidgetPlusChoice: DisplayRepresentation] =
        [.hidden: "Hidden", .inbox: "Inbox", .list: "Current list"]

    public var button: WidgetPlusButton { WidgetPlusButton(rawValue: rawValue) ?? .inbox }
}

@available(macOS 14.0, *)
public struct ErrandWidgetConfiguration: WidgetConfigurationIntent {
    public static let title: LocalizedStringResource = "Choose a list"
    public static let description = IntentDescription("Show a list from Errand.")

    // WidgetConfigurationIntent 的参数必须是可选的：系统没设过就是 nil，非可选的读出来直接
    // trap（AppIntents/IntentParameter.swift「Non-optional value can not be nil」）。
    // 没选过就画今天、不筛标签。
    @Parameter(title: "List")
    public var list: WidgetListEntity?

    @Parameter(title: "Tag")
    public var tag: WidgetTagEntity?

    @Parameter(title: "Plus Button", default: .inbox)
    public var plus: WidgetPlusChoice

    public init() {}

    public var selection: WidgetSelection {
        let view = list.flatMap { ViewID(key: $0.id) } ?? .today
        let filter = tag?.id
        return WidgetSelection(view: view, tag: (filter?.isEmpty ?? true) ? nil : filter)
    }
}
