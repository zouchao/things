// N41：Shortcuts 的参数选择器要能挑清单和项。EntityQuery 负责按 ID 取、按输入的字找、给候选。
// 找字用核心的搜索（和快速查找同一套规范化：全角、大小写、重音不论），清单名另加中英文两份资源。

import AppIntents
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import Foundation

public struct ErrandItemQuery: EntityStringQuery, EnumerableEntityQuery {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [ErrandItem] {
        try await ErrandIntentRuntime.run { runtime in
            identifiers.compactMap { try? runtime.library.item($0) }
        }
    }

    public func suggestedEntities() async throws -> [ErrandItem] {
        try await ErrandIntentRuntime.run { runtime in try runtime.library.todayItems() }
    }

    public func allEntities() async throws -> [ErrandItem] {
        try await ErrandIntentRuntime.run { runtime in try runtime.library.allItems() }
    }

    public func entities(matching string: String) async throws -> [ErrandItem] {
        try await ErrandIntentRuntime.run { runtime in
            let hits = try runtime.library.search(string)
            return hits.compactMap { try? runtime.library.item($0.id) }
        }
    }
}

public struct ErrandListQuery: EntityStringQuery, EnumerableEntityQuery {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [ErrandList] {
        try await ErrandIntentRuntime.run { runtime in
            let all = try runtime.library.lists()
            let wanted = Set(identifiers.map { $0.lowercased() })
            // 内置列表也认英文名（`Today`）和界面语言的名字，和 `errand show` 一样。
            return all.filter { wanted.contains($0.id.lowercased()) || wanted.contains($0.title.lowercased()) }
        }
    }

    public func suggestedEntities() async throws -> [ErrandList] {
        try await ErrandIntentRuntime.run { runtime in try runtime.library.lists() }
    }

    public func allEntities() async throws -> [ErrandList] {
        try await suggestedEntities()
    }

    public func entities(matching string: String) async throws -> [ErrandList] {
        try await ErrandIntentRuntime.run { runtime in
            try runtime.library.lists(matching: string)
        }
    }
}
