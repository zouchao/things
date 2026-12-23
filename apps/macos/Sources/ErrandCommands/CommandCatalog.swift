// 命令目录的 Swift 视图：读核心导出的 core/fixtures/commands/catalog.json（资源 Catalog/ 是指向它的
// 符号链接）。核心的 FFI 导出命令目录之后，这里改成调用绑定，测试不变。

import Foundation

/// 焦点上下文层，顺序即 ui-design.md §7 规则 1 的分派顺序。
public enum CommandScope: String, Decodable, Sendable, Comparable {
    case textEditing = "text_editing"
    case popover
    case list
    case window

    private var order: Int {
        switch self {
        case .textEditing: 0
        case .popover: 1
        case .list: 2
        case .window: 3
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.order < rhs.order }
}

public struct CommandSpec: Decodable, Equatable, Sendable {
    public let id: String
    public let resourceKey: String
    /// 帮助面板与菜单的分组，资源键为 `group.<group>`。
    public let group: String
    public let scope: CommandScope
    public let batch: Bool
    public let requiresSelection: Bool
    public let requirement: String
    public let milestone: String
    /// 当期交付：放进菜单、帮助面板并绑定默认键。
    public let isEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case id, group, scope, batch, requirement, milestone
        case resourceKey = "resource_key"
        case requiresSelection = "requires_selection"
        case isEnabled = "enabled"
    }
}

public struct CommandCatalog: Sendable {
    public let currentMilestone: String
    /// 核心目录的顺序，即帮助面板和菜单的顺序。
    public let commands: [CommandSpec]
    private let byID: [String: CommandSpec]

    public init(currentMilestone: String, commands: [CommandSpec]) {
        self.currentMilestone = currentMilestone
        self.commands = commands
        byID = Dictionary(uniqueKeysWithValues: commands.map { ($0.id, $0) })
    }

    public subscript(id: String) -> CommandSpec? { byID[id] }

    public static let shared: CommandCatalog = {
        guard let url = Bundle.module.url(forResource: "catalog", withExtension: "json", subdirectory: "Catalog"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data)
        else { fatalError("Catalog/catalog.json missing from the DaybookCommands bundle") }
        return CommandCatalog(currentMilestone: file.currentMilestone, commands: file.commands)
    }()

    private struct File: Decodable {
        let currentMilestone: String
        let commands: [CommandSpec]

        enum CodingKeys: String, CodingKey {
            case commands
            case currentMilestone = "current_milestone"
        }
    }
}
