// 帮助面板（⌘?，UI14）、工具提示和底部工具栏（ui-design.md §5.12、UI16）：
// 与菜单读同一份命令目录、同一张键位表和同一个 Localizer。

import Foundation

public struct ShortcutHelp: Sendable {
    public struct Row: Equatable, Sendable {
        public let commandID: String
        public let title: String
        /// 显示用键位，第一个是主键位；没有默认键位为空。
        public let keys: [String]
    }

    public struct Section: Equatable, Sendable {
        public let group: String
        public let title: String
        public let rows: [Row]
    }

    public let catalog: CommandCatalog
    public let keymap: MacKeymap

    public init(catalog: CommandCatalog, keymap: MacKeymap) {
        self.catalog = catalog
        self.keymap = keymap
    }

    /// 已启用的命令，按目录顺序分组；后续阶段的命令随功能注册后自动出现（UI07）。
    public func sections(localizer: Localizer) -> [Section] {
        var order: [String] = []
        var rows: [String: [Row]] = [:]
        for spec in catalog.commands where spec.isEnabled {
            if rows[spec.group] == nil { order.append(spec.group) }
            rows[spec.group, default: []].append(Row(
                commandID: spec.id,
                title: localizer[spec.resourceKey],
                keys: keymap.binding(for: spec.id)?.chords.map(\.display) ?? []
            ))
        }
        return order.map { Section(group: $0, title: localizer["group.\($0)"], rows: rows[$0] ?? []) }
    }

    /// "快速查找 (⌘F)"；没有键位时只有名称。
    public func tooltip(for commandID: String, localizer: Localizer) -> String {
        guard let spec = catalog[commandID] else { return commandID }
        let title = localizer[spec.resourceKey]
        guard let key = keymap.binding(for: commandID)?.chords.first?.display else { return title }
        return "\(title) (\(key))"
    }
}

/// 底部工具栏（ui-design.md §5.12）。置灰的按钮保留位置，只有分组标题按钮按视图出现。
public struct BottomToolbar: Sendable {
    public struct Button: Equatable, Sendable {
        public let commandID: String
        public let isEnabled: Bool
        public let tooltip: String
        /// 置灰时的原因文案，读屏和提示用。
        public let disabledReason: String?
    }

    public static let commandIDs = ["todo.create", "heading.create", "when.jump_start", "todo.move", "nav.quick_find"]

    public let dispatcher: KeyDispatcher

    public init(dispatcher: KeyDispatcher) {
        self.dispatcher = dispatcher
    }

    public func buttons(in context: FocusContext, localizer: Localizer) -> [Button] {
        let help = ShortcutHelp(catalog: dispatcher.catalog, keymap: dispatcher.keymap)
        return Self.commandIDs.compactMap { id in
            if id == "heading.create", context.view != .project { return nil }
            let reason = dispatcher.disabledReason(for: id, in: context)
            return Button(
                commandID: id,
                isEnabled: reason == nil,
                tooltip: help.tooltip(for: id, localizer: localizer),
                disabledReason: reason.map { localizer[$0.resourceKey] }
            )
        }
    }
}
