using Errand.App.Commands;

namespace Errand.App.Tests;

/// 分派结果怎么落到应用上。译自 TagShortcutRoutingTests、InputMethodTests、MarkdownMenuTests 里不依赖 AppKit 的部分；
/// 真实输入法和 WinUI 按键转换的那几条留到 A2w。
public class CommandRouterTests
{
    private const Modifiers Ctrl = Modifiers.Ctrl, Alt = Modifiers.Alt;

    private readonly List<string> performed = [];
    private readonly List<string> typed = [];
    private readonly List<KeyPress> unclaimed = [];
    private int beeps;
    private FocusContext context = new(ListKind.Anytime, SelectionCount: 1);

    private CommandRouter Router(bool claim = true) =>
        new(new KeyDispatcher(CommandCatalog.Shared, WindowsKeymap.Standard), () => context, performed.Add, typed.Add, () => beeps++)
        {
            Unclaimed = press =>
            {
                unclaimed.Add(press);
                return claim;
            },
        };

    private static KeyPress Char(string c, Modifiers modifiers = Modifiers.None) => new(Key.Character(c), modifiers, modifiers == 0 ? c : null);

    // 标签快捷键：Mac 是 ⌃ / ⌃⌥ + 键，Windows 是 Alt / Ctrl+Alt + 键（§7 标签分组）

    [Fact]
    public void UnclaimedAltChordGoesToTheTagShortcutHandler()
    {
        var router = Router();
        Assert.True(router.Route(Char("j", Alt)));
        Assert.True(router.Route(Char("j", Ctrl | Alt)));
        Assert.Equal([Alt, Ctrl | Alt], unclaimed.Select(p => p.Modifiers));
        context = context with { Popover = PopoverKind.JumpStart }; // 没有输入框的弹窗开着时同 Mac 的 ⌃J
        Assert.True(router.Route(Char("j", Alt)));
        Assert.Equal(3, unclaimed.Count);
    }

    [Fact]
    public void BoundChordsAndPlainKeysNeverReachIt()
    {
        var router = Router();
        router.Route(new KeyPress(Key.Right, Alt)); // nav.enter
        router.Route(Char("t", Ctrl | Alt)); // tags.window
        router.Route(Char("k", Ctrl));
        router.Route(Char("j", Ctrl)); // 没有绑定，但单独的 Ctrl 不是标签键
        router.Route(Char("j", Alt | Modifiers.Win));
        router.Route(Char("j"));
        Assert.Empty(unclaimed);
        Assert.Equal(["nav.enter", "tags.window", "todo.complete"], performed);
        Assert.Equal(["j"], typed);
    }

    [Fact]
    public void NotWhileComposingOrEditingText()
    {
        context = context with { IsTextEditing = true };
        Assert.False(Router().Route(Char("j", Alt)));
        Assert.False(Router().Route(Char("j", Ctrl | Alt))); // AltGr 打字在 Windows 上就是 Ctrl+Alt
        context = context with { IsTextEditing = false, IsComposing = true };
        Assert.False(Router().Route(Char("j", Alt)));
        Assert.Empty(unclaimed);
    }

    [Fact]
    public void ANoMatchFallsThrough()
    {
        Assert.False(Router(claim: false).Route(Char("q", Alt)));
        Assert.False(new CommandRouter(new KeyDispatcher(CommandCatalog.Shared, WindowsKeymap.Standard), () => context, performed.Add, typed.Add)
            .Route(Char("q", Alt))); // 没接处理器
    }

    // 输入法

    [Fact]
    public void ReturnWhileComposingPinyinDoesNotSaveOrOpenAnything()
    {
        context = new FocusContext(ListKind.Inbox, SelectionCount: 1, IsTextEditing: true, IsComposing: true);
        var router = Router();
        Assert.False(router.Route(new KeyPress(Key.Return))); // 交回给输入法
        Assert.False(router.Route(new KeyPress(Key.Return, Ctrl)));
        Assert.False(router.Route(Char("k", Ctrl)));
        Assert.False(router.Route(new KeyPress(Key.Delete)));
        Assert.Empty(performed);
    }

    [Fact]
    public void AfterCompositionEndsTheSameKeysRunCommandsAgain()
    {
        context = new FocusContext(ListKind.Inbox, SelectionCount: 1, IsTextEditing: true, IsComposing: true);
        var router = Router();
        router.Route(new KeyPress(Key.Return));
        context = context with { IsComposing = false };
        Assert.True(router.Route(new KeyPress(Key.Return, Ctrl)));
        Assert.Equal(["todo.save_close"], performed);
        Assert.False(router.Route(new KeyPress(Key.Return))); // 单独的回车仍是文本输入
        Assert.Equal(["todo.save_close"], performed);
    }

    [Fact]
    public void ReturnWhileComposingInQuickFindDoesNotJump()
    {
        context = new FocusContext(ListKind.Inbox, SelectionCount: 1, IsTextEditing: true, IsComposing: true, Popover: PopoverKind.QuickFind);
        var router = Router();
        Assert.False(router.Route(new KeyPress(Key.Return)));
        Assert.False(router.Route(new KeyPress(Key.Down)));
        Assert.Empty(performed);
        Assert.Empty(typed);
    }

    // 备注自己的快捷键

    private sealed class Editor : ITextShortcutHandling
    {
        public List<KeyChord> Handled { get; } = [];

        public bool PerformTextShortcut(KeyChord chord)
        {
            if (chord != new KeyChord(Key.Character("k"), Ctrl) && chord != new KeyChord(Key.Character("b"), Ctrl)) return false;
            Handled.Add(chord);
            return true;
        }
    }

    [Fact]
    public void MarkdownKeysGoToTheFocusedNoteFirstAndNotWhileComposing()
    {
        var editor = new Editor();
        var router = Router();
        router.Responder = () => editor;
        context = new FocusContext(ListKind.Inbox, SelectionCount: 1, IsTextEditing: true);
        Assert.True(router.Route(Char("k", Ctrl)));
        Assert.Equal([new KeyChord(Key.Character("k"), Ctrl)], editor.Handled);
        Assert.Empty(performed); // 备注里的 Ctrl+K 不是完成待办
        context = context with { IsComposing = true };
        Assert.False(router.Route(Char("b", Ctrl)));
        Assert.Single(editor.Handled);
        context = context with { IsComposing = false };
        router.Responder = () => null;
        Assert.True(router.Route(Char("k", Ctrl)));
        Assert.Equal(["todo.complete"], performed); // 备注之外（卡片标题）照常完成
    }

    // 编辑 ▸ 在文本中查找 / Markdown 子菜单

    [Fact]
    public void EditMenuHasFindInTextAndTheMarkdownSubmenu()
    {
        var zh = new Localizer(["zh-Hans"]);
        var edit = new CommandMenuBuilder(CommandCatalog.Shared, WindowsKeymap.Standard, zh).BuildMainMenu("Errand")
            .First(m => m.Title == zh["menu.edit"]).Submenu!;
        Assert.Equal(["menu.find_in_text", "menu.find_replace_in_text", "menu.find_next", "menu.find_previous", "menu.markdown"],
            edit.TakeLast(5).Select(i => i.Id));
        var markdown = edit[^1].Submenu!;
        Assert.Equal(4, markdown.Count(i => i.IsSeparator));
        Assert.Equal(
            [
                "markdown.heading1", "markdown.heading2", "markdown.heading3", "markdown.heading4", "markdown.heading5", "markdown.heading6",
                "markdown.bold", "markdown.italic", "markdown.highlight", "markdown.strike",
                "markdown.quote", "markdown.bullet_list", "markdown.numbered_list", "markdown.task_list", "markdown.complete_task", "markdown.cancel_task",
                "markdown.code", "markdown.code_block", "markdown.link", "markdown.indent", "markdown.outdent",
            ],
            markdown.Where(i => !i.IsSeparator).Select(i => i.Id));
        foreach (var item in markdown.Concat(edit.TakeLast(5)).Where(i => !i.IsSeparator)) Assert.NotEqual(item.Id, item.Title); // 都有译文
    }

    // 结果怎么落地

    [Fact]
    public void DisabledCommandsAreConsumedWithABeep()
    {
        context = context with { SelectionCount = 0 };
        Assert.True(Router().Route(Char("k", Ctrl)));
        Assert.Equal(1, beeps);
        Assert.Empty(performed);
    }

    [Fact]
    public void TextPopoverAndListKeysAreLeftToTheControls()
    {
        Assert.False(Router().Route(new KeyPress(Key.Down)));
        context = context with { Popover = PopoverKind.Move };
        Assert.False(Router().Route(new KeyPress(Key.Return)));
        context = new FocusContext(ListKind.Inbox, IsTextEditing: true);
        Assert.False(Router().Route(Char("z", Ctrl)));
        Assert.Empty(performed);
        Assert.Equal(0, beeps);
    }

    [Fact]
    public void MenuClicksFollowTheSameAvailability()
    {
        var router = Router();
        Assert.True(router.IsMenuCommandEnabled("todo.complete"));
        router.PerformMenuCommand("todo.complete");
        context = context with { SelectionCount = 0 };
        Assert.False(router.IsMenuCommandEnabled("todo.complete"));
        router.PerformMenuCommand("todo.complete");
        Assert.Equal(["todo.complete"], performed);
    }
}
