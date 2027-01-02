// 给标签设快捷键时查冲突（N77）：命令先认领的组合到不了标签（CommandRouter.Unclaimed 只收没人认领的），
// 设了也不会生效；同一个快捷键也不能给两个标签。命令有没有认领直接问 KeyDispatcher，不另写一套匹配规则。
// 对应 apps/macos/Sources/ErrandCommands/TagShortcutConflicts.swift，两端测试共用
// core/fixtures/keymap/tag_shortcut_conflicts.json。提示的界面在 WinUI 外壳里（A2w）：文案用 tags.conflict.*，
// 命令名用目录的 ResourceKey；有 Tag 冲突时不要给「仍然使用」，核心会拒绝保存。
using Errand.App.Store;

namespace Errand.App.Commands;

/// 标签快捷键的两种用法（ui-design.md §7 标签分组）。
public enum TagShortcutCombination
{
    /// Alt + 快捷键：开关选中项的这个标签。
    Toggle,
    /// Ctrl+Alt + 快捷键：按这个标签筛选。
    Filter,
}

public abstract record TagShortcutConflict
{
    /// 这个组合已是一条命令，按下去执行的是命令。
    public sealed record Command(string CommandId, TagShortcutCombination Combination, KeyChord Chord) : TagShortcutConflict;

    /// 已经给了另一个标签；核心会拒绝保存。
    public sealed record Tag(string TagId) : TagShortcutConflict;
}

public static class TagShortcutConflictDetection
{
    extension(TagShortcutCombination combination)
    {
        public Modifiers Modifiers =>
            combination == TagShortcutCombination.Toggle ? Commands.Modifiers.Alt : Commands.Modifiers.Ctrl | Commands.Modifiers.Alt;

        /// 按这个快捷键时分派器收到的键位（折叠规则见 Key.CharacterValue）：字母小写，Shift 标点还原成原键加 Shift。
        internal KeyChord Chord(string shortcut)
        {
            var key = shortcut.ToLowerInvariant();
            return Unshifted.TryGetValue(key, out var plain)
                ? new KeyChord(Key.Character(plain), combination.Modifiers | Commands.Modifiers.Shift)
                : new KeyChord(Key.Character(key), combination.Modifiers);
        }
    }

    extension(KeyDispatcher dispatcher)
    {
        /// 把 `shortcut` 给标签 `tagId` 会和什么冲突：先开关、后筛选，最后是别的标签；没有冲突为空。
        /// `tags` 是现有的全部标签，这个标签自己原来的快捷键不算。
        public IReadOnlyList<TagShortcutConflict> TagShortcutConflicts(string shortcut, string tagId, IEnumerable<TagInfo> tags)
        {
            // 标签快捷键在列表有焦点时用。命令当时不可用（Disabled）也会吃掉按键，一样算占用。
            var list = new FocusContext(ListKind.Anytime, SelectionCount: 1);
            var conflicts = new List<TagShortcutConflict>();
            foreach (var combination in Enum.GetValues<TagShortcutCombination>())
            {
                var chord = combination.Chord(shortcut);
                var command = dispatcher.Dispatch(new KeyPress(chord.Key, chord.Modifiers), list) switch
                {
                    DispatchResult.Perform(var id, _) => id,
                    DispatchResult.Disabled(var id, _) => id,
                    _ => null,
                };
                if (command is not null) conflicts.Add(new TagShortcutConflict.Command(command, combination, chord));
            }
            var key = shortcut.ToLowerInvariant();
            conflicts.AddRange(tags.Where(t => t.Id != tagId && t.Shortcut == key).Select(t => new TagShortcutConflict.Tag(t.Id)));
            return conflicts;
        }
    }

    /// US 布局的 Shift 标点，同 Mac 的 KeyChord.unshifted。
    private static readonly Dictionary<string, string> Unshifted = new()
    {
        ["}"] = "]", ["{"] = "[", [">"] = ".", ["<"] = ",", ["?"] = "/", ["!"] = "1", ["+"] = "=", ["_"] = "-",
    };
}
