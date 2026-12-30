// 按资源键查文案（requirements.md §6 第 6 条、design.md §2 第 5 点：核心只给资源键，文案在平台层）。
// 回退顺序：BCP 47 具体区域 → 去掉最右边的子标签 → … → 语言 → 英文。逐键回退：某个键在
// zh-Hant 里缺失时用 zh，再缺用 en；连 en 都没有时显示资源键本身，让漏翻一眼可见。

import Foundation

public struct Localizer: Sendable {
    public let chain: [String]
    private let tables: [String: [String: String]]

    public init(tables: [String: [String: String]] = Localizer.bundledTables, languages: [String]) {
        self.tables = tables
        chain = Self.fallbackChain(for: languages)
    }

    /// 跟随系统的首选语言（UI 语言与区域格式独立，这里只看语言）。
    public static var system: Localizer { Localizer(languages: Locale.preferredLanguages) }

    public subscript(key: String) -> String {
        for tag in chain {
            if let text = tables[tag]?[key] { return text }
        }
        return key
    }

    public static func fallbackChain(for languages: [String]) -> [String] {
        var chain: [String] = []
        func add(_ tag: String) { if !chain.contains(tag) { chain.append(tag) } }
        for raw in languages {
            let tag = raw.replacingOccurrences(of: "_", with: "-")
            var parts = tag.split(separator: "-").map(String.init)
            guard !parts.isEmpty else { continue }
            add(parts.joined(separator: "-"))
            // zh-CN、zh-TW 没写书写系统时补上，否则 zh-CN 会跳过 zh-Hans 表。
            if parts[0] == "zh", parts.count >= 2, parts[1].count != 4, let script = Self.chineseScript[parts[1]] {
                add("zh-\(script)")
                add("zh")
                continue
            }
            while parts.count > 1 {
                parts.removeLast()
                add(parts.joined(separator: "-"))
            }
        }
        add("en")
        return chain
    }

    private static let chineseScript: [String: String] = [
        "CN": "Hans", "SG": "Hans", "MY": "Hans", "TW": "Hant", "HK": "Hant", "MO": "Hant",
    ]

    /// 首批中英文，随模块打包（Localization/*.json）。键见 CommandCatalog、CommandMenuBuilder、QuickJumpKeys。
    public static let bundledTables: [String: [String: String]] = {
        var tables: [String: [String: String]] = [:]
        for tag in ["en", "zh-Hans"] {
            guard let url = Bundle.module.url(forResource: tag, withExtension: "json", subdirectory: "Localization"),
                  let data = try? Data(contentsOf: url),
                  let table = try? JSONDecoder().decode([String: String].self, from: data)
            else { fatalError("Localization/\(tag).json missing from the ErrandCommands bundle") }
            tables[tag] = table
        }
        return tables
    }()
}

/// 快速跳转（ui-design.md §5.13，与 Things 的 View → Go To 一致）的资源键。
public enum QuickJumpKeys {
    public static let all = [
        "jump.tomorrow", "jump.deadlines", "jump.repeating", "jump.all_projects", "jump.logged_projects", "jump.notes",
        // N65：外部源不占侧边栏，入口在快速查找里（Jira／Teams／日历）。
        "jump.jira", "jump.teams", "jump.calendar",
        "jump.settings",
    ]
}
