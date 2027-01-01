// Windows 默认键位（ui-design.md §7「Errand Windows」列）。只引用核心的命令 ID；
// 菜单、工具提示、帮助面板和分派器都读这一张表。对应 apps/macos/Sources/ErrandCommands/MacKeymap.swift。
// 选键原则（§7 规则 2）：⌘ → Ctrl，⌥ → Alt，避开输入法和系统占用的组合；与 Mac 不同的键位清单由 CatalogConsistencyTests 钉住。
namespace Errand.App.Commands;

/// <param name="CommandId">命令 ID。</param>
/// <param name="Chords">第一个是菜单与提示显示的主键位。</param>
/// <param name="IsGlobal">系统级全局快捷键（快速添加）：由外壳用 RegisterHotKey 注册，不进菜单键位，也不参与分派。</param>
public sealed record KeyBinding(string CommandId, IReadOnlyList<KeyChord> Chords, bool IsGlobal = false)
{
    public KeyBinding(string commandId, Key key, Modifiers modifiers = Modifiers.None, bool isGlobal = false)
        : this(commandId, [new KeyChord(key, modifiers)], isGlobal)
    {
    }

    public KeyBinding(string commandId, string character, Modifiers modifiers) : this(commandId, Key.Character(character), modifiers)
    {
    }
}

public sealed class WindowsKeymap
{
    private readonly Dictionary<string, KeyBinding> byId;
    private readonly ILookup<KeyChord, string> byChord;

    public IReadOnlyList<KeyBinding> Bindings { get; }

    public WindowsKeymap(IReadOnlyList<KeyBinding> bindings)
    {
        Bindings = bindings;
        byId = bindings.ToDictionary(b => b.CommandId);
        byChord = bindings.Where(b => !b.IsGlobal).SelectMany(b => b.Chords.Select(chord => (chord, b.CommandId)))
            .ToLookup(x => x.chord, x => x.CommandId);
    }

    public KeyBinding? Binding(string commandId) => byId.GetValueOrDefault(commandId);

    /// 一个键位在不同的分派层可以各有一条命令（Ctrl+Enter：文本框里是保存并关闭，列表里是在新窗口打开项目）。
    public IEnumerable<string> CommandIds(KeyChord chord) => byChord[chord];

    /// 目录里有、但故意没有默认键位的命令，以及原因。
    public static IReadOnlyDictionary<string, string> UnboundByDesign { get; } = new Dictionary<string, string>
    {
        ["tags.toggle"] = "Alt + the tag's own shortcut, defined per tag (ui-design.md §7)",
        ["tags.filter"] = "Ctrl+Alt + the tag's own shortcut, defined per tag (ui-design.md §7)",
        ["area.create"] = "sidebar footer menu (ui-design.md §5.10); no key in §7",
        ["todo.reopen"] = "clicking a closed row's checkbox; no key in §7",
        ["todo.restore"] = "trash row menu and dragging out of the trash; no key in §7",
        ["todo.reorder"] = "drag and drop with neighbour IDs; Ctrl+↑/↓ are todo.move_up/down",
        ["when.set"] = "a date picked in Jump Start or a drop on an Upcoming day/month; no key of its own",
        ["nav.tomorrow"] = "View › Go To and Quick Find (N34, Things: a hidden list, no key)",
        ["nav.notes"] = "View › Go To and Quick Find (N34, Errand's own list)",
        ["nav.deadlines"] = "View › Go To and Quick Find (N29, Things: a hidden list, no key)",
        ["nav.repeating"] = "View › Go To and Quick Find (N29, Things: a hidden list, no key)",
        ["nav.all_projects"] = "View › Go To and Quick Find (N29, Things: a hidden list, no key)",
        ["nav.logged_projects"] = "View › Go To and Quick Find (N29, Things: a hidden list, no key)",
        ["deadline.clear"] = "the clear button in the deadline picker; no key in §7",
        ["repeat.new_todo"] = "File menu only, like Things (File › New Repeating To-Do has no shortcut)",
        ["repeat.edit"] = "Ctrl+Shift+R on a template or copy opens the same RepeatPicker; menu item; no key in §7",
        ["repeat.pause"] = "template card and row menu (ui-design §5.7); no key in §7",
        ["repeat.resume"] = "template card and row menu (ui-design §5.7); no key in §7",
        ["repeat.stop"] = "template card and row menu, after a confirmation (ui-design §5.7); no key in §7",
        ["repeat.create_next"] = "template card, Upcoming and the Repeating list (requirements §2.4); no key in §7",
        ["repeat.skip"] = "row menu on an upcoming occurrence; no key in §7",
        ["repeat.complete_occurrence"] = "checking a forecast row or Ctrl+K on it (ui-design §5.1); no key of its own",
        ["repeat.reschedule"] = "Update Rule in the question asked when a repeating to-do is moved (ui-design §5.7); no key of its own",
        ["repeat.materialise"] = "clicking a reminder of a future occurrence (design §4.6); no key of its own",
        ["reminder.clear"] = "Clear in Jump Start and the × on the card's date row; no key in §7",
        ["checklist.edit"] = "typing in a checklist row of the open card; no key in §7",
        ["checklist.toggle"] = "clicking a checklist item's checkbox; no key in §7",
        ["checklist.delete"] = "Backspace in an empty checklist row, or its row menu; no key in §7",
        ["checklist.reorder"] = "dragging a checklist row inside the card; no key in §7",
        ["heading.reorder"] = "dragging a heading row (ui-design.md §5.16); no key in §7",
        ["heading.rename"] = "the heading's ··· menu (ui-design.md §5.16); no key in §7",
        ["heading.archive"] = "the heading's ··· menu or its Archive button (§5.16); no key in §7",
        ["heading.restore"] = "the Archived Headings section at the project's bottom (§5.16); no key in §7",
        ["heading.convert"] = "the heading's ··· menu (ui-design.md §5.16); no key in §7",
        ["heading.move"] = "the heading's ··· menu opens the Move menu with projects only (I2, Things); no key of its own",
        ["todo.remove_from_project"] = "the row's context menu (I2, Things: Remove From Project); no key of its own",
        ["todo.convert"] = "the row's context menu and Items menu (N12, Things: Convert to Project…); Things has no key for it",
        ["note.create"] = "File menu (N31); Things' shortcut list (article 2785159) has no key for a note",
        ["todo.convert_to_note"] = "the row's context menu and Items menu (N31, Things: Convert to Note); Things has no key for it",
        ["note.convert_to_todo"] = "the row's context menu and Items menu, the way back (N31); no key",
        ["todo.get_info"] = "the row's context menu and Items menu (N26, Things: Get Info…); Things has no key for it",
        ["edit.copy_text"] = "Share › Copy and Edit › Copy As › Plain Text (N30, Things); Things has no key for it",
        ["edit.copy_json"] = "Share › Copy as JSON and Edit › Copy As › JSON (N30, Things); Things has no key for it",
        ["edit.copy_link"] = "Share › Copy Link and Edit › Copy As › Link (N26, Things); Things has no key for it",
        ["trash.empty"] = "the Empty Trash button in the Trash, after confirming; no key in §7",
        ["todo.delete_forever"] = "Shortcuts' Delete Items with Delete Immediately on (N43); Things has no menu item or key for it",
        ["todo.set_completion_date"] = "Shortcuts' Edit Items › Completion Date (N43); no menu item or key in Things",
        ["todo.set_creation_date"] = "Shortcuts' Edit Items › Creation Date (N43); no menu item or key in Things",
        ["tag.create"] = "the Tags window (Ctrl+Alt+T); no key in §7",
        ["tag.rename"] = "the Tags window (Ctrl+Alt+T); no key in §7",
        ["tag.set_parent"] = "the Tags window (Ctrl+Alt+T); no key in §7",
        ["tag.set_shortcut"] = "the Tags window (Ctrl+Alt+T); no key in §7",
        ["tag.delete"] = "the Tags window (Ctrl+Alt+T); no key in §7",
        ["search.continue"] = "the last row of Quick Find (ui-design.md §5.13); no key in §7",
        ["area.rename"] = "the area title (edit in place), its ··· menu and the sidebar context menu (L2, Things); no key",
        ["area.delete"] = "the area's ··· menu and the sidebar context menu, after confirming (L2, Things); no key",
        ["area.reorder"] = "dragging an area row in the sidebar (N6, Things); Things has no key for it",
        ["project.reorder"] = "dragging a project row in the sidebar (N6, Things); Things has no key for it",
        ["project.duplicate"] = "the project's ··· menu (L2, Things: More → Duplicate Project); Ctrl+D on a selected project row",
        ["window.print"] = "File menu only: the Errand Windows column in §7 is —",
    };

    private const Modifiers Ctrl = Modifiers.Ctrl, Alt = Modifiers.Alt, Shift = Modifiers.Shift;

    public static WindowsKeymap Standard { get; } = new(
    [
        new("todo.create", "n", Ctrl),
        new("todo.create_below", Key.Space),
        new("checklist.add", "c", Ctrl | Shift),
        new("project.create", "n", Ctrl | Alt),
        new("heading.create", "n", Ctrl | Shift),
        new("heading.create_from_selection", "n", Ctrl | Alt | Shift),
        // Ctrl+Space、Win+Space 是输入法切换；Mac 首次启用时录制，Windows 有默认键位。
        new("quick_add.show", Key.Space, Alt | Shift, isGlobal: true),
        new("quick_add.autofill", Key.Character("a"), Alt | Shift, isGlobal: true),

        new("todo.open", Key.Return),
        new("todo.save_close", Key.Return, Ctrl),
        new("todo.duplicate", "d", Ctrl),
        new("edit.copy", "c", Ctrl),
        new("edit.paste", "v", Ctrl),
        new("todo.complete", "k", Ctrl),
        new("todo.cancel", "k", Ctrl | Alt),
        new("todo.log_completed", "y", Ctrl | Shift),
        new("todo.delete", Key.Delete),
        new("edit.undo", "z", Ctrl),
        new("edit.redo", "y", Ctrl),

        new("select.first", Key.Up, Alt),
        new("select.last", Key.Down, Alt),
        new("select.extend_up", Key.Up, Shift),
        new("select.extend_down", Key.Down, Shift),
        new("select.extend_top", Key.Up, Alt | Shift),
        new("select.extend_bottom", Key.Down, Alt | Shift),
        new("select.all", "a", Ctrl),

        new("todo.move", "m", Ctrl | Shift),
        new("todo.move_copied_here", "v", Ctrl | Alt),
        new("todo.move_up", Key.Up, Ctrl),
        new("todo.move_down", Key.Down, Ctrl),
        new("todo.move_top", Key.Up, Ctrl | Alt),
        new("todo.move_bottom", Key.Down, Ctrl | Alt),

        new("when.jump_start", "s", Ctrl),
        new("when.today", "t", Ctrl),
        new("when.evening", "e", Ctrl),
        new("when.anytime", "r", Ctrl),
        new("when.someday", "o", Ctrl),
        new("when.next_day", "]", Ctrl),
        new("when.prev_day", "[", Ctrl),
        new("when.next_week", "]", Ctrl | Shift),
        new("when.prev_week", "[", Ctrl | Shift),
        new("deadline.set", "d", Ctrl | Shift),
        // 中文输入法用 Ctrl+. / Ctrl+, 切换中英文标点，所以加 Alt。
        new("deadline.next_day", ".", Ctrl | Alt),
        new("deadline.prev_day", ",", Ctrl | Alt),
        new("deadline.next_week", ".", Ctrl | Alt | Shift),
        new("deadline.prev_week", ",", Ctrl | Alt | Shift),
        new("repeat.set", "r", Ctrl | Shift),
        new("reminder.set", "a", Ctrl | Shift),

        new("tags.edit", "t", Ctrl | Shift),
        new("tags.window", "t", Ctrl | Alt),
        // §7 的表里没有这一条；Mac 是 ⌃⌫，按同一原则换。
        new("tags.clear", Key.Delete, Ctrl),
        new("tags.clear_filter", Key.Escape),

        new("nav.quick_find", "f", Ctrl),
        new("nav.popover", "o", Ctrl | Shift),
        new("nav.inbox", "1", Ctrl),
        new("nav.today", "2", Ctrl),
        new("nav.upcoming", "3", Ctrl),
        new("nav.anytime", "4", Ctrl),
        new("nav.someday", "5", Ctrl),
        new("nav.logbook", "6", Ctrl),
        new("nav.trash", "7", Ctrl),
        new("nav.reveal", "l", Ctrl),
        // 表里是「Enter 或 Alt+→」。Enter 已是 todo.open：在项目行上打开即进入项目，由处理器判断。
        new("nav.enter", Key.Right, Alt),
        new("nav.back", Key.Left, Alt),
        // 与移到顶部／底部同一个键位：列表聚焦时归列表层，侧边栏聚焦时才落到这里（窗口层）。
        new("nav.sidebar_prev", Key.Up, Ctrl | Alt),
        new("nav.sidebar_next", Key.Down, Ctrl | Alt),
        // §7 的表里没有这一条；Mac 是 ⌘↩，按同一原则换（列表层；文本框里 Ctrl+Enter 仍是保存并关闭）。
        new("nav.open_in_new_window", Key.Return, Ctrl),

        new("window.new", "w", Ctrl | Shift),
        new("window.toggle_sidebar", "/", Ctrl),
        new("window.toggle_toolbar", "b", Ctrl | Alt),
        new("view.toggle_later", "e", Ctrl | Shift),
        new("app.settings", ",", Ctrl | Shift),
        new("help.shortcuts", "/", Ctrl | Shift),
    ]);
}
