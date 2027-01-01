using Errand.App.Commands;
using static Errand.App.Commands.DispatchResult;

namespace Errand.App.Tests;

/// ui-design.md §7 规则 1：输入法组合 → 文本编辑 → 最上层弹窗 → 列表 → 窗口，一次只消费一次。
/// 译自 apps/macos/Tests/ErrandCommandsTests/KeyDispatcherTests.swift，只换修饰键和 §7 里 Windows 不同的键位。
public class KeyDispatcherTests
{
    private const Modifiers Ctrl = Modifiers.Ctrl, Alt = Modifiers.Alt, Shift = Modifiers.Shift, Win = Modifiers.Win;

    private readonly KeyDispatcher dispatcher = new(CommandCatalog.Shared, WindowsKeymap.Standard);
    private readonly FocusContext listWithOne = new(ListKind.Inbox, SelectionCount: 1);

    private DispatchResult Press(Key key, Modifiers modifiers, FocusContext context) => dispatcher.Dispatch(new KeyPress(key, modifiers), context);
    private DispatchResult Press(Key key, FocusContext context) => Press(key, Modifiers.None, context);
    private DispatchResult Press(string c, Modifiers modifiers, FocusContext context) => Press(Key.Character(c), modifiers, context);
    private DispatchResult Press(string c, FocusContext context) => Press(c, Modifiers.None, context);

    // 输入法组合

    [Fact]
    public void ReturnWhileComposingGoesToTheInputMethodNotToCommands()
    {
        var context = listWithOne with { IsTextEditing = true, IsComposing = true };
        Assert.Equal(new Composing(), Press(Key.Return, context));
        Assert.Equal(new Composing(), Press(Key.Return, Ctrl, context)); // 选字时 Ctrl+Enter 不能保存并关闭
        Assert.Equal(new Composing(), Press("k", Ctrl, context));
        Assert.Equal(new Composing(), Press(Key.Escape, context));
    }

    [Fact]
    public void ComposingWinsEvenOverAPopover()
    {
        var context = listWithOne with { Popover = PopoverKind.QuickFind, IsTextEditing = true, IsComposing = true };
        Assert.Equal(new Composing(), Press(Key.Return, context));
        Assert.Equal(new Composing(), Press(Key.Down, context));
    }

    // 文本编辑

    [Fact]
    public void TextEditingKeepsItsOwnKeys()
    {
        var context = listWithOne with { IsTextEditing = true };
        Assert.Equal(new Text(), Press(Key.Return, context)); // 标题里的回车不是 todo.open
        Assert.Equal(new Text(), Press(Key.Space, context));
        Assert.Equal(new Text(), Press(Key.Delete, context)); // 删一个字，不是删任务
        Assert.Equal(new Text(), Press(Key.Backspace, context));
        Assert.Equal(new Text(), Press("z", Ctrl, context)); // UX12：编辑器里的撤销是文本撤销
        Assert.Equal(new Text(), Press(Key.Up, Ctrl, context));
        Assert.Equal(new Text(), Press("a", context));
    }

    [Fact]
    public void TextEditingScopeCommandRunsBeforeListAndWindow() =>
        Assert.Equal(new Perform("todo.save_close", CommandScope.TextEditing), Press(Key.Return, Ctrl, listWithOne with { IsTextEditing = true }));

    [Fact]
    public void NonTextChordsFallThroughWhileEditing()
    {
        var context = listWithOne with { IsTextEditing = true };
        Assert.Equal(new Perform("todo.complete", CommandScope.List), Press("k", Ctrl, context));
        Assert.Equal(new Perform("nav.quick_find", CommandScope.Window), Press("f", Ctrl, context));
    }

    // 弹窗

    [Fact]
    public void TopPopoverOwnsNavigationKeysAndBlocksTheList()
    {
        var context = listWithOne with { Popover = PopoverKind.Move };
        Assert.Equal(new Popover(), Press(Key.Return, context)); // 回车确认弹窗，不是 todo.open
        Assert.Equal(new Popover(), Press(Key.Escape, context));
        Assert.Equal(new Popover(), Press(Key.Down, context));
        Assert.Equal(new Popover(), Press("a", context));
        Assert.Equal(new Unhandled(), Press("k", Ctrl, context)); // 列表命令到不了弹窗下面的列表
        Assert.Equal(new Perform("edit.undo", CommandScope.Window), Press("z", Ctrl, context));
    }

    // 列表

    [Fact]
    public void ListCommandsActOnSelection()
    {
        Assert.Equal(new Perform("todo.open", CommandScope.List), Press(Key.Return, listWithOne));
        Assert.Equal(new Perform("todo.delete", CommandScope.List), Press(Key.Delete, listWithOne));
        Assert.Equal(new Perform("todo.create_below", CommandScope.List), Press(Key.Space, listWithOne));
        Assert.Equal(new Perform("todo.complete", CommandScope.List), Press("k", Ctrl, listWithOne));
        Assert.Equal(new Perform("when.next_week", CommandScope.List), Press("]", Ctrl | Shift, listWithOne));
    }

    [Fact]
    public void SelectionRulesDisableWithAReason()
    {
        Assert.Equal(new Disabled("todo.complete", DisabledReason.NoSelection), Press("k", Ctrl, listWithOne with { SelectionCount = 0 }));
        var many = listWithOne with { SelectionCount = 3 };
        Assert.Equal(new Perform("todo.complete", CommandScope.List), Press("k", Ctrl, many)); // 完成支持批量
        Assert.Equal(new Disabled("todo.open", DisabledReason.NotBatch), Press(Key.Return, many));
    }

    [Fact]
    public void TypingInTheListStartsTypeTravel()
    {
        Assert.Equal(new TypeTravel("m"), dispatcher.Dispatch(new KeyPress(Key.Character("m"), Text: "m"), listWithOne));
        Assert.Equal(new TypeTravel("M"), dispatcher.Dispatch(new KeyPress(Key.Character("m"), Shift, "M"), listWithOne));
        Assert.Equal(new TypeTravel("买"), dispatcher.Dispatch(new KeyPress(Key.Character("买"), Text: "买"), listWithOne));
        Assert.Equal(new List(), Press(Key.Down, listWithOne)); // 单独的方向键移动选中
        Assert.Equal(new Unhandled(), Press("m", Alt, listWithOne));
    }

    /// 控制字符、不可见字符、空白不算打字（Swift 的 typedText 里的几条排除）。
    [Fact]
    public void ControlCharactersAndWhitespaceAreNotTyping()
    {
        foreach (var text in new[] { "", "\uD83D", "\b", "\u001b", "\u200b", "\uF700", "\uF8FF", " ", "\u3000", "\u00A0" })
            Assert.Equal(new Unhandled(), dispatcher.Dispatch(new KeyPress(Key.Character("m"), Text: text), listWithOne));
        foreach (var text in new[] { "é", "\uF6FF", "\uF900", "😀", " a" })
            Assert.Equal(new TypeTravel(text), dispatcher.Dispatch(new KeyPress(Key.Character("m"), Text: text), listWithOne));
        Assert.Equal(new Unhandled(), Press(Key.Backspace, listWithOne)); // §7：列表里只有 Delete 删除，Backspace 不绑定
    }

    [Fact]
    public void NoTypeTravelWhenTheListIsNotFocused()
    {
        var sidebar = listWithOne with { ListFocused = false };
        Assert.Equal(new Unhandled(), Press("m", sidebar));
        Assert.Equal(new Unhandled(), Press("k", Ctrl, sidebar));
    }

    // 窗口

    [Fact]
    public void WindowCommandsAndViewAvailability()
    {
        Assert.Equal(new Perform("todo.create", CommandScope.Window), Press("n", Ctrl, listWithOne));
        Assert.Equal(new Disabled("todo.create", DisabledReason.NotInThisView), Press("n", Ctrl, listWithOne with { View = ListKind.Logbook }));
        Assert.Equal(new Disabled("heading.create", DisabledReason.NotInThisView), Press("n", Ctrl | Shift, listWithOne)); // 分组标题只在项目里
        Assert.Equal(new Perform("heading.create", CommandScope.List), Press("n", Ctrl | Shift, listWithOne with { View = ListKind.Project }));
    }

    /// N35：Mac 的 ⌘P 在 Windows 没有键位（§7 表里是「—」），只从菜单走；哪种焦点下都可用，没有东西可打印时置灰。
    [Fact]
    public void PrintWorksFromAnyFocusAndIsDisabledWhenThereIsNothingToPrint()
    {
        var editing = listWithOne with { IsTextEditing = true };
        foreach (var context in new[]
                 {
                     listWithOne, editing, editing with { Popover = PopoverKind.QuickFind },
                     new FocusContext(ListKind.Logbook), new FocusContext(ListKind.Filtered),
                 })
        {
            Assert.Null(dispatcher.DisabledReason("window.print", context));
            Assert.Equal(new Unhandled(), Press("p", Ctrl, context));
        }
        var empty = new FocusContext(ListKind.Inbox) { HasNothingToPrint = true };
        Assert.Equal(DisabledReason.NothingToPrint, dispatcher.DisabledReason("window.print", empty));
        Assert.Equal("没有可以打印的内容", new Localizer(["zh-Hans"])[DisabledReason.NothingToPrint.ResourceKey]);
        Assert.Equal("There is nothing to print", new Localizer(["en"])[DisabledReason.NothingToPrint.ResourceKey]);
    }

    [Fact]
    public void LaterMilestoneCommandsAreNotDispatched()
    {
        Assert.Equal(new Perform("window.new", CommandScope.Window), Press("w", Ctrl | Shift, listWithOne));
        // Ctrl+Enter：列表里是在新窗口打开选中的项目，文本框里仍是保存并关闭卡片。
        Assert.Equal(new Perform("nav.open_in_new_window", CommandScope.List), Press(Key.Return, Ctrl, listWithOne));
        Assert.Equal(new Perform("todo.save_close", CommandScope.TextEditing), Press(Key.Return, Ctrl, listWithOne with { IsTextEditing = true }));
        Assert.Equal(new Perform("repeat.set", CommandScope.List), Press("r", Ctrl | Shift, listWithOne));
        Assert.Equal(new Perform("reminder.set", CommandScope.List), Press("a", Ctrl | Shift, listWithOne));

        // 目录里还没启用的命令：键位已经在表里也不分派，菜单和帮助里也没有。
        var later = new CommandCatalog("m1", [CommandCatalog.Shared["todo.complete"]! with { IsEnabled = false }]);
        var notYet = new KeyDispatcher(later, WindowsKeymap.Standard);
        Assert.Equal(new Unhandled(), notYet.Dispatch(new KeyPress(Key.Character("k"), Ctrl), listWithOne));
        Assert.Equal(DisabledReason.NotInThisView, notYet.DisabledReason("todo.complete", listWithOne));
        Assert.Empty(new ShortcutHelp(later, WindowsKeymap.Standard).Sections(new Localizer(["en"])));
    }

    // C5：拷贝与把拷贝的项移到这里

    [Fact]
    public void CtrlCCopiesTheListSelectionButStaysTextCopyInAField()
    {
        Assert.Equal(new Perform("edit.copy", CommandScope.List), Press("c", Ctrl, listWithOne));
        Assert.Equal(new Disabled("edit.copy", DisabledReason.NoSelection), Press("c", Ctrl, listWithOne with { SelectionCount = 0 }));
        Assert.Equal(new Text(), Press("c", Ctrl, listWithOne with { IsTextEditing = true }));
    }

    [Fact]
    public void MoveCopiedHereNeedsErrandItemsAndAListThatTakesThem()
    {
        const string id = "todo.move_copied_here";
        var context = listWithOne with { PasteboardHasItems = true };
        Assert.Equal(new Perform(id, CommandScope.List), Press("v", Ctrl | Alt, context));
        Assert.Null(dispatcher.DisabledReason(id, context));
        context = context with { SelectionCount = 0 };
        Assert.Null(dispatcher.DisabledReason(id, context)); // 不需要选中：移的是拷贝的那些

        var nothing = context with { PasteboardHasItems = false };
        Assert.Equal(DisabledReason.NothingCopied, dispatcher.DisabledReason(id, nothing));
        Assert.Equal(new Disabled(id, DisabledReason.NothingCopied), Press("v", Ctrl | Alt, nothing));

        ListKind[] closed = [ListKind.Logbook, ListKind.Trash, ListKind.Upcoming, ListKind.Filtered];
        foreach (var view in Enum.GetValues<ListKind>())
            Assert.Equal((view, closed.Contains(view) ? DisabledReason.CannotTakeItems : (DisabledReason?)null),
                (view, dispatcher.DisabledReason(id, context with { View = view })));
    }

    // 只消费一次

    [Fact]
    public void EveryBoundChordResolvesToAtMostOneCommand()
    {
        FocusContext[] contexts =
        [
            listWithOne, listWithOne with { IsTextEditing = true }, listWithOne with { Popover = PopoverKind.JumpStart },
            listWithOne with { ListFocused = false },
        ];
        foreach (var chord in WindowsKeymap.Standard.Bindings.Where(b => !b.IsGlobal).SelectMany(b => b.Chords))
        foreach (var context in contexts)
            if (dispatcher.Dispatch(new KeyPress(chord.Key, chord.Modifiers), context) is Perform(var id, var layer))
                Assert.Equal([id], WindowsKeymap.Standard.CommandIds(chord).Where(c => CommandCatalog.Shared[c]?.Scope == layer));
    }

    // Windows 与 Mac 不同的键位（§7）

    /// 重做是 Ctrl+Y；Mac 的 ⇧⌘Z 换过来的 Ctrl+Shift+Z 没有绑定。文本框里 Ctrl+Y 归文本重做。
    [Fact]
    public void RedoIsCtrlYNotCtrlShiftZ()
    {
        Assert.Equal(new Perform("edit.redo", CommandScope.Window), Press("y", Ctrl, listWithOne));
        Assert.Equal(new Unhandled(), Press("z", Ctrl | Shift, listWithOne));
        Assert.Equal(new Text(), Press("y", Ctrl, listWithOne with { IsTextEditing = true }));
        Assert.Equal(new Perform("todo.log_completed", CommandScope.Window), Press("y", Ctrl | Shift, listWithOne));
    }

    /// Ctrl+Alt+↑/↓：列表聚焦时移到顶部／底部，侧边栏聚焦时换上一项／下一项。
    [Fact]
    public void CtrlAltArrowsMoveInTheListAndNavigateInTheSidebar()
    {
        var sidebar = listWithOne with { ListFocused = false };
        Assert.Equal(new Perform("todo.move_top", CommandScope.List), Press(Key.Up, Ctrl | Alt, listWithOne));
        Assert.Equal(new Perform("todo.move_bottom", CommandScope.List), Press(Key.Down, Ctrl | Alt, listWithOne));
        Assert.Equal(new Perform("nav.sidebar_prev", CommandScope.Window), Press(Key.Up, Ctrl | Alt, sidebar));
        Assert.Equal(new Perform("nav.sidebar_next", CommandScope.Window), Press(Key.Down, Ctrl | Alt, sidebar));
        // 列表里没有选中项：列表那条认领并说明原因，不会漏到侧边栏
        Assert.Equal(new Disabled("todo.move_top", DisabledReason.NoSelection), Press(Key.Up, Ctrl | Alt, listWithOne with { SelectionCount = 0 }));
    }

    /// Alt+←/→ 顶替 Mac 的 ⌘←/⌘→：弹窗开着时不归弹窗（同 ⌘←），文本框里归文本框。Alt+↑/↓ 仍按 ⌥ 处理，归弹窗。
    [Fact]
    public void AltLeftAndRightAreShortcutsButAltUpAndDownBelongToThePopover()
    {
        var popover = listWithOne with { Popover = PopoverKind.JumpStart };
        Assert.Equal(new Perform("nav.enter", CommandScope.List), Press(Key.Right, Alt, listWithOne));
        Assert.Equal(new Perform("nav.back", CommandScope.Window), Press(Key.Left, Alt, popover));
        Assert.Equal(new Unhandled(), Press(Key.Right, Alt, popover));
        Assert.Equal(new Popover(), Press(Key.Down, Alt, popover));
        Assert.Equal(new Text(), Press(Key.Left, Alt, listWithOne with { IsTextEditing = true }));
    }

    /// 文本框里归文本框的 Ctrl 组合：剪切、全选、按词删除和移动，不论列表里同一个键绑了什么。
    [Fact]
    public void WordEditingChordsStayInTheTextField()
    {
        var editing = listWithOne with { IsTextEditing = true };
        foreach (var c in new[] { "z", "y", "x", "c", "v", "a" }) Assert.Equal((c, new Text()), (c, Press(c, Ctrl, editing)));
        Assert.Equal(new Text(), Press(Key.Backspace, Ctrl, editing));
        Assert.Equal(new Text(), Press(Key.Delete, Ctrl, editing));
        Assert.Equal(new Perform("tags.clear", CommandScope.List), Press(Key.Delete, Ctrl, listWithOne)); // 列表里去掉全部标签
        foreach (var arrow in new[] { Key.Up, Key.Down, Key.Left, Key.Right })
        foreach (var modifiers in new[] { Ctrl, Ctrl | Shift, Alt, Alt | Shift })
            Assert.Equal((arrow, modifiers, new Text()), (arrow, modifiers, Press(arrow, modifiers, editing)));
    }

    /// Win 组合归系统：不算打字，也不交给文本框或弹窗。
    [Fact]
    public void WinCombinationsAreNeverInput()
    {
        foreach (var context in new[]
                 {
                     listWithOne, listWithOne with { IsTextEditing = true }, listWithOne with { Popover = PopoverKind.Move },
                 })
            Assert.Equal(new Unhandled(), Press("m", Win, context));
    }
}
