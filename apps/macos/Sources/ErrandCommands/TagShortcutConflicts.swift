// 给标签设快捷键时查冲突（N77）：命令先认领的组合到不了标签（CommandRouter.unclaimed 只收没人认领的），
// 设了也不会生效；同一个快捷键也不能给两个标签。命令有没有认领直接问 KeyDispatcher，不另写一套匹配规则。
// Windows 是 apps/windows/Errand.App/Commands/TagShortcutConflicts.cs，两端测试共用
// core/fixtures/keymap/tag_shortcut_conflicts.json。

import Foundation

/// 标签快捷键的两种用法（ui-design.md §7 标签分组）。
public enum TagShortcutCombination: String, CaseIterable, Sendable {
    /// ⌃ + 快捷键：开关选中项的这个标签。
    case toggle
    /// ⌃⌥ + 快捷键：按这个标签筛选。
    case filter

    public var modifiers: Modifiers { self == .toggle ? .control : [.control, .option] }

    /// 按这个快捷键时分派器收到的键位，折叠同 `KeyPress(NSEvent)`：字母小写，⇧ 标点还原成原键加 ⇧。
    func chord(for shortcut: String) -> KeyChord {
        let key = shortcut.lowercased()
        guard let base = KeyChord.unshifted[key] else { return KeyChord(.character(key), modifiers) }
        return KeyChord(.character(base), modifiers.union(.shift))
    }
}

public enum TagShortcutConflict: Equatable, Sendable {
    /// 这个组合已是一条命令，按下去执行的是命令。
    case command(String, combination: TagShortcutCombination, chord: KeyChord)
    /// 已经给了另一个标签（ID）；核心会拒绝保存。
    case tag(String)
}

extension KeyDispatcher {
    /// 把 `shortcut` 给标签 `tagID` 会和什么冲突：先开关、后筛选，最后是别的标签；没有冲突为空。
    /// `tags` 是现有的全部标签，这个标签自己原来的快捷键不算。
    public func tagShortcutConflicts(_ shortcut: String, for tagID: String,
                                     tags: [(id: String, shortcut: String?)]) -> [TagShortcutConflict] {
        // 标签快捷键在列表有焦点时用。命令当时不可用（disabled）也会吃掉按键，一样算占用。
        let list = FocusContext(view: .anytime, selectionCount: 1)
        let commands: [TagShortcutConflict] = TagShortcutCombination.allCases.compactMap { combination in
            let chord = combination.chord(for: shortcut)
            switch dispatch(KeyPress(key: chord.key, modifiers: chord.modifiers), in: list) {
            case .perform(let id, _), .disabled(let id, _): return .command(id, combination: combination, chord: chord)
            default: return nil
            }
        }
        let key = shortcut.lowercased()
        return commands + tags.filter { $0.id != tagID && $0.shortcut == key }.map { .tag($0.id) }
    }
}
