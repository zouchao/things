// 按焦点上下文分派按键（ui-design.md §7 规则 1）：输入法组合 → 文本编辑 → 最上层弹窗 → 列表 → 窗口，
// 第一层认领后不再往下传，一次按键只消费一次。外壳只负责把按键和焦点状态交进来。
// 移植自 apps/macos/Sources/ErrandCommands/KeyDispatcher.swift；分派结果与 Swift 的逐条比对见 MacParityTests。
using System.Globalization;
using System.Text;
using System.Text.Json;
using static Errand.App.Commands.DisabledReason;

namespace Errand.App.Commands;

/// 当前显示的列表。决定"日志、垃圾箱中置灰""只在项目视图出现"等可用条件（ui-design.md §5.12）。
public enum ListKind
{
    Inbox, Today, Upcoming, Anytime, Someday, Logbook, Trash, Project, Area,
    /// 只列一天的页：明天、某一天（N34）。
    Day,
    /// 快速查找打开的只读过滤视图（ui-design.md §5.13）。
    Filtered,
}

public enum PopoverKind
{
    QuickFind, JumpStart, Deadline, Move, Navigation, Tags, RepeatPicker, Info,
}

/// <param name="View">当前显示的列表。</param>
/// <param name="SelectionCount">选中几项。</param>
/// <param name="ListFocused">主列表持有焦点（不是侧边栏、不是工具栏）。</param>
/// <param name="IsTextEditing">焦点在文本输入上（卡片标题、备注、弹窗里的过滤框）。</param>
/// <param name="IsComposing">输入法正在组字。</param>
/// <param name="Popover">最上层弹窗；没有为 null。</param>
/// <param name="PasteboardHasItems">剪贴板里有 Ctrl+C 拷贝的 Errand 任务：Ctrl+Alt+V 才可用。</param>
public sealed record FocusContext(
    ListKind View,
    int SelectionCount = 0,
    bool ListFocused = true,
    bool IsTextEditing = false,
    bool IsComposing = false,
    PopoverKind? Popover = null,
    bool PasteboardHasItems = false)
{
    /// 选中项不能设重复的原因（I4，Things）：副本、重复项目里的任务。窗口按选中的行算好。
    public RepeatUnavailable? RepeatUnavailable { get; init; }
    /// 快速添加开着（N28）：「重复…」置灰，不能落到主窗口的选中项上。
    public bool IsQuickEntryOpen { get; init; }
    /// 选中的全是重复模板（或计划里它的期次，N13）：「修改规则」只对一个可用。
    public bool SelectionIsAllTemplates { get; init; }
    /// 选中的都能转换为项目（N12、N33）。窗口按选中的行算好。
    public bool CanConvertToProject { get; init; }
    /// 选中的都能转换为笔记（N31）：同上，在重复项目里也行。
    public bool CanConvertToNote { get; init; }
    /// 选中的全是笔记（N31）：完成、截止日期、提醒、重复都没有。
    public bool SelectionIsAllNotes { get; init; }
    /// 当前的列表（或打开着的搜索结果页）是空的（N35）：没有东西可打印。
    public bool HasNothingToPrint { get; init; }
    /// 选中的笔记能转换为任务：全是笔记，不在垃圾箱里。
    public bool NotesAreConvertible => SelectionIsAllNotes && View != ListKind.Trash;
}

/// 为什么不能给选中项设重复（Things 的 Q&A：「Why can't I make a to-do repeat?」）。
public enum RepeatUnavailable
{
    /// 副本（或计划里的预测行）：模板已经在重复了。
    RepeatCopy,
    /// 重复项目里的任务不能单独重复。
    InsideRepeatingProject,
}

/// 命令禁用的原因：菜单、工具提示据此说明为什么不能用（ui-design.md §7 规则 1）。
public enum DisabledReason
{
    NoSelection,
    NotBatch,
    NotInThisView,
    /// Ctrl+Alt+V：剪贴板里没有拷贝的 Errand 任务。
    NothingCopied,
    /// Ctrl+Alt+V：日志、垃圾箱、计划（没有日期可给）和只读的过滤视图不能放入任务。
    CannotTakeItems,
    /// 重复：副本不能再设重复。
    RepeatCopy,
    /// 重复：重复项目里的任务不能单独重复。
    InsideRepeatingProject,
    /// 修改规则：选中的不是一个重复模板。
    NotATemplate,
    /// 转换为项目（N12）：选中的有项目、重复的、已关闭的或垃圾箱里的任务。
    CannotConvert,
    /// 笔记（N31）没有完成、截止日期、提醒、重复。
    IsNote,
    /// 转换为笔记：项目、笔记、重复的、已关闭的或垃圾箱里的。
    CannotConvertToNote,
    /// 转换为任务：选中的不全是笔记，或在垃圾箱里。
    NotANote,
    /// 打印：列表里什么都没有。
    NothingToPrint,
}

public static class DisabledReasonText
{
    extension(DisabledReason reason)
    {
        /// 与 Mac 相同的稳定名字（no_selection）。
        public string RawValue => JsonNamingPolicy.SnakeCaseLower.ConvertName(reason.ToString());
        public string ResourceKey => "disabled." + reason.RawValue;
    }
}

public abstract record DispatchResult
{
    /// 交给输入法（选字、回车上屏），命令一概不响应。
    public sealed record Composing : DispatchResult;
    /// 交给文本输入框自己处理（插入字符、移动光标、文本撤销）。
    public sealed record Text : DispatchResult;
    /// 交给最上层弹窗（过滤输入、↑↓、Enter、Esc）。
    public sealed record Popover : DispatchResult;
    /// 交给列表的原生处理（↑↓ 移动选中）。
    public sealed record List : DispatchResult;
    public sealed record Perform(string CommandId, CommandScope Layer) : DispatchResult;
    /// 命令认领了这个键，但当前不可用；按键被消费，不再往下传。
    public sealed record Disabled(string CommandId, DisabledReason Reason) : DispatchResult;
    /// 在列表里直接打字：打开快速查找并把这段文字填进查找框。
    public sealed record TypeTravel(string Typed) : DispatchResult;
    public sealed record Unhandled : DispatchResult;
}

public sealed class KeyDispatcher(CommandCatalog catalog, WindowsKeymap keymap)
{
    public CommandCatalog Catalog { get; } = catalog;
    public WindowsKeymap Keymap { get; } = keymap;

    public DispatchResult Dispatch(KeyPress press, FocusContext context)
    {
        // 1. 输入法组合：组字期间的回车、Esc、方向键都属于输入法。
        if (context.IsComposing) return new DispatchResult.Composing();

        // 同一个键位在不同层可以各有一条命令（WindowsKeymap.CommandIds），每一层只认自己那一条。
        var specs = Keymap.CommandIds(press.Chord).Select(id => Catalog[id]).OfType<CommandSpec>().Where(s => s.IsEnabled).ToList();
        CommandSpec? Spec(CommandScope scope) => specs.Find(s => s.Scope == scope);
        var shortcut = press.Chord.IsShortcut;

        // 2. 文本编辑
        if (context.IsTextEditing)
        {
            if (Spec(CommandScope.TextEditing) is { } spec) return Run(spec, context);
            if (!shortcut || TextEditingChords.Contains(press.Chord)) return new DispatchResult.Text();
        }

        // 3. 最上层弹窗：不是快捷键组合的键全归弹窗；列表层被遮住，只有窗口层命令还能用。
        if (context.Popover is not null)
        {
            if (Spec(CommandScope.Popover) is { } spec) return Run(spec, context);
            if (!shortcut) return new DispatchResult.Popover();
        }
        else if (context.ListFocused)
        {
            // 4. 列表
            if (Spec(CommandScope.List) is { } spec) return Run(spec, context);
            if (specs.Count == 0 && !shortcut)
            {
                if (ListNavigationKeys.Contains(press.Key)) return new DispatchResult.List();
                if (TypedText(press) is { } text) return new DispatchResult.TypeTravel(text);
            }
        }

        // 5. 窗口
        return Spec(CommandScope.Window) is { } window ? Run(window, context) : new DispatchResult.Unhandled();
    }

    /// 菜单点击、工具栏按钮走同一套可用条件；null 表示可用。
    public DisabledReason? DisabledReason(string commandId, FocusContext context) =>
        Catalog[commandId] is { IsEnabled: true } spec ? Reason(spec, context) : NotInThisView;

    private static DispatchResult Run(CommandSpec spec, FocusContext context) =>
        Reason(spec, context) is { } reason
            ? new DispatchResult.Disabled(spec.Id, reason)
            : new DispatchResult.Perform(spec.Id, spec.Scope);

    private static DisabledReason? Reason(CommandSpec spec, FocusContext context)
    {
        if (spec.Id == "todo.move_copied_here")
        {
            if (!context.PasteboardHasItems) return NothingCopied;
            if (CannotTakeItemsIn.Contains(context.View)) return CannotTakeItems;
        }
        if (OnlyIn.TryGetValue(spec.Id, out var only) && !only.Contains(context.View)) return NotInThisView;
        if (NotIn.TryGetValue(spec.Id, out var not) && not.Contains(context.View)) return NotInThisView;
        if (spec.RequiresSelection)
        {
            if (context.SelectionCount == 0 && (context.View != ListKind.Project || !OnOpenProject.Contains(spec.Id))) return NoSelection;
            if (!spec.Batch && context.SelectionCount > 1) return NotBatch;
        }
        if (context.SelectionIsAllNotes && NotForNotes.Contains(spec.Id)) return IsNote;
        return spec.Id switch
        {
            "repeat.set" when context.IsQuickEntryOpen => NotInThisView,
            "repeat.set" when context.RepeatUnavailable is { } why =>
                why == RepeatUnavailable.RepeatCopy ? RepeatCopy : InsideRepeatingProject,
            "repeat.edit" when !context.SelectionIsAllTemplates => NotATemplate,
            "todo.convert" when !context.CanConvertToProject => CannotConvert,
            "todo.convert_to_note" when !context.CanConvertToNote => CannotConvertToNote,
            "note.convert_to_todo" when !context.NotesAreConvertible => NotANote,
            "window.print" when context.HasNothingToPrint => NothingToPrint,
            _ => null,
        };
    }

    /// 没有选中项时作用于打开的项目（N26，Things：点侧边栏的项目，再 Items → Get Info）。
    private static readonly HashSet<string> OnOpenProject = ["todo.get_info", "edit.copy_text", "edit.copy_json", "edit.copy_link"];

    /// 笔记没有的（N31）：完成状态、截止日期、提醒、重复。混着任务时照常可用，只作用于任务。
    private static readonly HashSet<string> NotForNotes =
    [
        "todo.complete", "todo.cancel", "todo.reopen",
        "deadline.set", "deadline.next_day", "deadline.prev_day", "deadline.next_week", "deadline.prev_week", "deadline.clear",
        "reminder.set", "reminder.clear", "repeat.set", "repeat.edit",
    ];

    /// 只在某些列表里可用的命令。
    private static readonly Dictionary<string, HashSet<ListKind>> OnlyIn = new()
    {
        ["heading.create"] = [ListKind.Project],
        ["heading.create_from_selection"] = [ListKind.Project],
        ["view.toggle_later"] = [ListKind.Project, ListKind.Area],
    };

    /// 在某些列表里置灰的命令（ui-design.md §5.12：日志、垃圾箱中不能新建；重复、有截止日期、笔记等只读的列表也是）。
    private static readonly Dictionary<string, HashSet<ListKind>> NotIn = new()
    {
        ["todo.create"] = [ListKind.Logbook, ListKind.Trash, ListKind.Filtered],
        ["todo.create_below"] = [ListKind.Logbook, ListKind.Trash, ListKind.Filtered],
        ["note.create"] = [ListKind.Logbook, ListKind.Trash, ListKind.Filtered],
        ["edit.paste"] = [ListKind.Filtered],
        ["todo.duplicate"] = [ListKind.Trash],
    };

    /// 不能把任务移进来的列表（Ctrl+Alt+V）：计划要一个具体日期，移进来时没有可给的（明天、某一天的页有，N34）。
    private static readonly HashSet<ListKind> CannotTakeItemsIn = [ListKind.Logbook, ListKind.Trash, ListKind.Upcoming, ListKind.Filtered];

    /// 文本框里归文本编辑本身的组合：撤销重做（UX12）、剪切拷贝粘贴、全选、按词删除、按词／行移动光标。
    private static readonly HashSet<KeyChord> TextEditingChords =
    [
        .. new[] { "z", "y", "x", "c", "v", "a" }.Select(c => new KeyChord(Key.Character(c), Modifiers.Ctrl)),
        new(Key.Backspace, Modifiers.Ctrl),
        // Ctrl+Delete 在列表里去掉全部标签（tags.clear）；在文本框里仍是删字。
        new(Key.Delete, Modifiers.Ctrl),
        .. from arrow in new[] { Key.Up, Key.Down, Key.Left, Key.Right }
           from modifiers in new[] { Modifiers.Ctrl, Modifiers.Ctrl | Modifiers.Shift, Modifiers.Alt, Modifiers.Alt | Modifiers.Shift }
           select new KeyChord(arrow, modifiers),
    ];

    private static readonly HashSet<Key> ListNavigationKeys = [Key.Up, Key.Down, Key.Left, Key.Right, Key.Tab, Key.Escape];

    private static string? TypedText(KeyPress press)
    {
        if ((press.Text ?? press.Key.CharacterValue) is not { Length: > 0 } text) return null;
        // 半个代理对、控制字符、不可见字符、私用区字符不算打字；只有空白也不算。
        if (!Rune.TryGetRuneAt(text, 0, out var first)) return null;
        if (Rune.GetUnicodeCategory(first) is UnicodeCategory.Control or UnicodeCategory.Format) return null;
        if (first.Value is >= 0xF700 and <= 0xF8FF) return null;
        return string.IsNullOrWhiteSpace(text) ? null : text;
    }
}
