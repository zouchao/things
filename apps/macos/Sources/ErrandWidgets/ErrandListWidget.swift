// N42：小组件本体和时间线提供者。系统问「现在画什么」时，只读打开共享容器里的副本，
// 算出这一刻和下一个零点的两条内容（WidgetTimelinePlan）。应用在每次提交后也会主动 reload。

import AppIntents
import ErrandCommands
import ErrandList
import ErrandStore
import Foundation
import SwiftUI
import WidgetKit

@available(macOS 14.0, *)
public struct ErrandTimelineProvider: AppIntentTimelineProvider {
    public typealias Entry = WidgetEntry
    public typealias Intent = ErrandWidgetConfiguration

    public init() {}

    public func placeholder(in context: Context) -> WidgetEntry {
        WidgetEntry(date: .now, content: .unavailable(.standard, size: Self.size(context.family)))
    }

    public func snapshot(for configuration: ErrandWidgetConfiguration, in context: Context) async -> WidgetEntry {
        let selection = configuration.selection
        let size = Self.size(context.family)
        let plus = configuration.plus.button
        return await MainActor.run {
            let content = WidgetLibrary.shared().content(selection, size: size, today: LocalDay.today())
            return WidgetEntry(date: .now, content: content, plus: plus)
        }
    }

    public func timeline(for configuration: ErrandWidgetConfiguration,
                         in context: Context) async -> Timeline<WidgetEntry> {
        let selection = configuration.selection
        let size = Self.size(context.family)
        let plus = configuration.plus.button
        let entries = await MainActor.run {
            WidgetTimelinePlan.entries(now: .now) { day in
                WidgetLibrary.shared().content(selection, size: size, today: day)
            }.map { WidgetEntry(date: $0.date, content: $0.content, plus: plus) }
        }
        return Timeline(entries: entries, policy: .atEnd)
    }

    static func size(_ family: WidgetFamily) -> WidgetSize {
        switch family {
        case .systemSmall: .small
        case .systemMedium: .medium
        default: .large
        }
    }
}

@available(macOS 14.0, *)
public struct ErrandListWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: ErrandListWidget.kind, intent: ErrandWidgetConfiguration.self,
                               provider: ErrandTimelineProvider()) { entry in
            ErrandWidgetView(content: entry.content, plus: entry.plus)
        }
        .configurationDisplayName(LocalizedStringResource(stringLiteral: L10n["widget.name"]))
        .description(LocalizedStringResource(stringLiteral: L10n["widget.description"]))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }

    /// 应用 reloadTimelines(ofKind:) 用的名字。
    public static let kind = "app.errand.widget.list"
}