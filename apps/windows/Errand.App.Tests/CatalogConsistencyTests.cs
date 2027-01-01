using Errand.App.Commands;

namespace Errand.App.Tests;

/// 菜单、帮助与命令一致：键位表、菜单、帮助面板、工具提示都从核心导出的命令目录
/// （core/fixtures/commands/catalog.json）和同一张 Windows 键位表生成。
/// 译自 apps/macos/Tests/ErrandCommandsTests/CatalogConsistencyTests.swift。
public class CatalogConsistencyTests
{
    private readonly CommandCatalog catalog = CommandCatalog.Shared;
    private readonly WindowsKeymap keymap = WindowsKeymap.Standard;

    [Fact]
    public void CatalogLoadsFromCoreExportIncludingCoreCommandIds()
    {
        Assert.Equal("m2", catalog.CurrentMilestone);
        foreach (var id in new[] { "todo.create", "todo.complete", "edit.undo", "nav.quick_find", "repeat.set", "reminder.set", "window.new" })
            Assert.True(catalog[id]?.IsEnabled, id);
        Assert.Equal(CommandScope.List, catalog["todo.complete"]?.Scope);
        Assert.True(catalog["todo.complete"]?.Batch);
        Assert.Null(catalog["no.such.command"]);
    }

    [Fact]
    public void KeymapReferencesOnlyCatalogCommands()
    {
        Assert.All(keymap.Bindings, b => Assert.True(catalog[b.CommandId] is not null, $"keymap binds unknown command {b.CommandId}"));
        Assert.All(WindowsKeymap.UnboundByDesign.Keys, id => Assert.True(catalog[id] is not null, $"unknown command {id}"));
    }

    [Fact]
    public void EveryCatalogCommandIsBoundOrExplicitlyUnbound()
    {
        foreach (var spec in catalog.Commands)
        {
            var bound = keymap.Binding(spec.Id) is not null;
            var exempt = WindowsKeymap.UnboundByDesign.ContainsKey(spec.Id);
            Assert.True(bound != exempt, $"{spec.Id}: bound={bound} exempt={exempt}");
        }
        Assert.DoesNotContain(WindowsKeymap.UnboundByDesign.Values, string.IsNullOrWhiteSpace);
    }

    /// 一个键位在同一个分派层只能有一条命令；不同层可以共用。Windows 上共用的有两处：
    /// Ctrl+Enter（同 Mac 的 ⌘↩），以及 Ctrl+Alt+↑/↓（列表里移到顶部／底部，侧边栏里上一项／下一项，§7）。
    [Fact]
    public void NoChordIsBoundTwiceInTheSameLayer()
    {
        var all = keymap.Bindings.SelectMany(b => b.Chords.Select(chord => (chord, b.CommandId, catalog[b.CommandId]!.Scope))).ToList();
        Assert.Empty(all.GroupBy(x => (x.chord, x.Scope)).Where(g => g.Count() > 1)
            .Select(g => $"{g.Key.chord.Display} bound to {string.Join(", ", g.Select(x => x.CommandId))}"));
        Assert.Equal(["todo.save_close", "nav.open_in_new_window"], keymap.CommandIds(new(Key.Return, Modifiers.Ctrl)));
        Assert.Equal(["todo.move_top", "nav.sidebar_prev"], keymap.CommandIds(new(Key.Up, Modifiers.Ctrl | Modifiers.Alt)));
        Assert.Equal(["todo.move_bottom", "nav.sidebar_next"], keymap.CommandIds(new(Key.Down, Modifiers.Ctrl | Modifiers.Alt)));
        Assert.Equal(3, all.GroupBy(x => x.chord).Count(g => g.Count() > 1));
    }

    /// 系统级全局快捷键不能和应用内的任何一层撞：注册之后应用自己也收不到那个组合。
    [Fact]
    public void GlobalChordsAreNotUsedInsideTheApp()
    {
        var globals = keymap.Bindings.Where(b => b.IsGlobal).ToList();
        Assert.Equal(["quick_add.show", "quick_add.autofill"], globals.Select(b => b.CommandId));
        foreach (var chord in globals.SelectMany(b => b.Chords)) Assert.Empty(keymap.CommandIds(chord));
    }

    /// ui-design.md §7「Errand Windows」列逐条（Mac 那边只抽查，这里整列都钉住）。
    public static readonly Dictionary<string, string> DesignTable = new()
    {
        ["todo.create"] = "Ctrl+N", ["todo.create_below"] = "Space", ["edit.paste"] = "Ctrl+V", ["checklist.add"] = "Ctrl+Shift+C",
        ["project.create"] = "Ctrl+Alt+N", ["heading.create"] = "Ctrl+Shift+N", ["heading.create_from_selection"] = "Ctrl+Alt+Shift+N",
        ["quick_add.show"] = "Alt+Shift+Space", ["quick_add.autofill"] = "Alt+Shift+A",
        ["todo.open"] = "Enter", ["todo.save_close"] = "Ctrl+Enter", ["todo.duplicate"] = "Ctrl+D", ["edit.copy"] = "Ctrl+C",
        ["todo.complete"] = "Ctrl+K", ["todo.cancel"] = "Ctrl+Alt+K", ["todo.log_completed"] = "Ctrl+Shift+Y",
        ["todo.delete"] = "Delete", ["edit.undo"] = "Ctrl+Z", ["edit.redo"] = "Ctrl+Y",
        ["select.first"] = "Alt+↑", ["select.last"] = "Alt+↓", ["select.extend_up"] = "Shift+↑", ["select.extend_down"] = "Shift+↓",
        ["select.extend_top"] = "Alt+Shift+↑", ["select.extend_bottom"] = "Alt+Shift+↓", ["select.all"] = "Ctrl+A",
        ["todo.move"] = "Ctrl+Shift+M", ["todo.move_copied_here"] = "Ctrl+Alt+V", ["todo.move_up"] = "Ctrl+↑", ["todo.move_down"] = "Ctrl+↓",
        ["todo.move_top"] = "Ctrl+Alt+↑", ["todo.move_bottom"] = "Ctrl+Alt+↓",
        ["when.jump_start"] = "Ctrl+S", ["when.today"] = "Ctrl+T", ["when.evening"] = "Ctrl+E", ["when.anytime"] = "Ctrl+R",
        ["when.someday"] = "Ctrl+O", ["when.next_day"] = "Ctrl+]", ["when.prev_day"] = "Ctrl+[",
        ["when.next_week"] = "Ctrl+Shift+]", ["when.prev_week"] = "Ctrl+Shift+[",
        ["deadline.set"] = "Ctrl+Shift+D", ["deadline.next_day"] = "Ctrl+Alt+.", ["deadline.prev_day"] = "Ctrl+Alt+,",
        ["deadline.next_week"] = "Ctrl+Alt+Shift+.", ["deadline.prev_week"] = "Ctrl+Alt+Shift+,",
        ["repeat.set"] = "Ctrl+Shift+R", ["reminder.set"] = "Ctrl+Shift+A",
        ["tags.edit"] = "Ctrl+Shift+T", ["tags.window"] = "Ctrl+Alt+T", ["tags.clear_filter"] = "Esc",
        ["nav.quick_find"] = "Ctrl+F", ["nav.popover"] = "Ctrl+Shift+O",
        ["nav.inbox"] = "Ctrl+1", ["nav.today"] = "Ctrl+2", ["nav.upcoming"] = "Ctrl+3", ["nav.anytime"] = "Ctrl+4",
        ["nav.someday"] = "Ctrl+5", ["nav.logbook"] = "Ctrl+6", ["nav.trash"] = "Ctrl+7", ["nav.reveal"] = "Ctrl+L",
        ["nav.enter"] = "Alt+→", ["nav.back"] = "Alt+←", ["nav.sidebar_prev"] = "Ctrl+Alt+↑", ["nav.sidebar_next"] = "Ctrl+Alt+↓",
        ["window.new"] = "Ctrl+Shift+W", ["window.toggle_sidebar"] = "Ctrl+/", ["window.toggle_toolbar"] = "Ctrl+Alt+B",
        ["view.toggle_later"] = "Ctrl+Shift+E", ["app.settings"] = "Ctrl+Shift+,", ["help.shortcuts"] = "Ctrl+?",
    };

    /// §7 的表里没有、但 Mac 键位表里有的两条，Windows 的取法（见 W1A-REPORT.md）。
    public static readonly Dictionary<string, string> NotInDesignTable = new()
    {
        ["nav.open_in_new_window"] = "Ctrl+Enter", ["tags.clear"] = "Ctrl+Delete",
    };

    [Fact]
    public void WindowsDefaultsMatchUIDesignTable()
    {
        var expected = DesignTable.Concat(NotInDesignTable).ToDictionary();
        Assert.Equal(expected.OrderBy(p => p.Key, StringComparer.Ordinal),
            keymap.Bindings.ToDictionary(b => b.CommandId, b => b.Chords[0].Display).OrderBy(p => p.Key, StringComparer.Ordinal));
        Assert.All(keymap.Bindings, b => Assert.Single(b.Chords));
        Assert.Contains("window.print", WindowsKeymap.UnboundByDesign.Keys); // 表里这一格是「—」
    }

    /// Mac 键位机械换算（⌘→Ctrl、⌥→Alt、⌃→Ctrl、⌫→Delete）之后和 Windows 键位不同的，正好是这些。
    /// 两张表谁改了键位，这里都会报出来。
    [Fact]
    public void DifferencesFromTheMacKeymapAreExactlyTheDocumentedOnes()
    {
        var mac = MacFixtures.Dispatch().ToDictionary(r => r.Command, r => Translate(r.MacKey));
        var windows = keymap.Bindings.ToDictionary(b => b.CommandId, b => b.Chords[0].Display);
        var different = mac.Keys.Union(windows.Keys).Where(id => mac.GetValueOrDefault(id) != windows.GetValueOrDefault(id));
        Assert.Equal(new[]
        {
            "app.settings", "deadline.next_day", "deadline.next_week", "deadline.prev_day", "deadline.prev_week",
            "edit.redo", "nav.back", "nav.enter", "nav.sidebar_next", "nav.sidebar_prev", "quick_add.autofill", "quick_add.show",
            "tags.window", "window.new", "window.print", "window.toggle_toolbar",
        }, different.Order(StringComparer.Ordinal));

        static string Translate(string key)
        {
            string[] modifiers =
            [
                .. key.Contains('⌘') || key.Contains('⌃') ? ["Ctrl"] : Array.Empty<string>(),
                // ⌃⌘ 一起按时多出来的 ⌃ 没有对应键，换算不出来
                .. key.Contains('⌘') && key.Contains('⌃') ? ["⌃"] : Array.Empty<string>(),
                .. key.Contains('⌥') ? ["Alt"] : Array.Empty<string>(),
                .. key.Contains('⇧') ? ["Shift"] : Array.Empty<string>(),
            ];
            var rest = key.Trim('⌃', '⌥', '⇧', '⌘') switch { "↩" => "Enter", "⎋" => "Esc", "⌫" => "Delete", var k => k };
            return string.Join("+", [.. modifiers, rest]);
        }
    }

    /// §7 规则 2：要避开的组合一条都没绑（中文输入法的 Ctrl+. / Ctrl+,，输入法切换的 Ctrl+Space、Win+Space，
    /// 系统的 Ctrl+Esc、Alt+F4 一类），Win 键归系统。
    [Fact]
    public void ReservedWindowsChordsAreNotBound()
    {
        var bound = keymap.Bindings.SelectMany(b => b.Chords).ToHashSet();
        foreach (var chord in new KeyChord[]
                 {
                     new(Key.Character("."), Modifiers.Ctrl), new(Key.Character(","), Modifiers.Ctrl), new(Key.Space, Modifiers.Ctrl),
                     new(Key.Escape, Modifiers.Ctrl), new(Key.Escape, Modifiers.Ctrl | Modifiers.Shift), new(Key.Escape, Modifiers.Alt),
                     new(Key.Space, Modifiers.Alt), new(Key.Tab, Modifiers.Alt), new(Key.Delete, Modifiers.Ctrl | Modifiers.Alt),
                 })
            Assert.DoesNotContain(chord, bound);
        Assert.DoesNotContain(bound, c => c.Modifiers.HasFlag(Modifiers.Win));
    }

    [Fact]
    public void ChordDisplayUsesWindowsNamesAndOrder()
    {
        Assert.Equal("Win+Ctrl+Alt+Shift+X", new KeyChord(Key.Character("x"), Modifiers.Win | Modifiers.Shift | Modifiers.Alt | Modifiers.Ctrl).Display);
        Assert.Equal("Ctrl+?", new KeyChord(Key.Character("/"), Modifiers.Ctrl | Modifiers.Shift).Display);
        Assert.Equal("Shift+/", new KeyChord(Key.Character("/"), Modifiers.Shift).Display);
        Assert.Equal(["Enter", "Esc", "Delete", "Backspace", "Space", "Tab", "↑", "↓", "←", "→"],
            new[] { Key.Return, Key.Escape, Key.Delete, Key.Backspace, Key.Space, Key.Tab, Key.Up, Key.Down, Key.Left, Key.Right }
                .Select(k => new KeyChord(k).Display));
    }

    // 菜单

    private IReadOnlyList<MenuItem> Menu(string language) =>
        new CommandMenuBuilder(catalog, keymap, new Localizer([language])).BuildMainMenu("Errand");

    private static IEnumerable<MenuItem> Flatten(IEnumerable<MenuItem> items) =>
        items.SelectMany(i => new[] { i }.Concat(Flatten(i.Submenu ?? [])));

    [Fact]
    public void EveryEnabledCommandIsInTheMenuOnceWithItsKey()
    {
        var en = new Localizer(["en"]);
        var byId = Flatten(Menu("en")).ToLookup(i => i.Id ?? "");
        foreach (var spec in catalog.Commands)
        {
            var found = byId[spec.Id].ToList();
            if (!spec.IsEnabled || CommandMenuBuilder.NotInMenu.Contains(spec.Id))
            {
                Assert.True(found.Count == 0, $"{spec.Id} should not be in the menu");
                continue;
            }
            Assert.True(found.Count == 1, $"{spec.Id} should appear exactly once, found {found.Count}");
            Assert.Equal(en[CommandMenuBuilder.CopyAs.GetValueOrDefault(spec.Id, spec.ResourceKey)], found[0].Title);
            var binding = keymap.Binding(spec.Id);
            Assert.Equal(binding is { IsGlobal: false } ? binding.Chords[0].Display : "", found[0].KeyText);
        }
    }

    /// N35（Things 的 File › Print）：文件菜单的最后一项，和新窗口隔一条线。Windows 上没有键位。
    [Theory]
    [InlineData("zh-Hans", "文件", "打印…")]
    [InlineData("en", "File", "Print…")]
    public void PrintIsTheLastItemOfTheFileMenu(string language, string file, string title)
    {
        var items = Menu(language).First(m => m.Title == file).Submenu!;
        Assert.Equal(title, items[^1].Title);
        Assert.Equal("", items[^1].KeyText);
        Assert.True(items[^2].IsSeparator);
    }

    [Fact]
    public void MenuTitlesFollowUILanguage() =>
        Assert.Equal("完成", Flatten(Menu("zh-Hans-CN")).First(i => i.Id == "todo.complete").Title);

    /// 菜单的整体形状与 Mac 相同：应用、文件、编辑、项目、显示、帮助，没有重叠或首尾的分隔线。
    [Fact]
    public void MenuShapeMatchesTheMacMenuBar()
    {
        var en = new Localizer(["en"]);
        var menu = Menu("en");
        Assert.Equal(["Errand", .. new[] { "menu.file", "menu.edit", "menu.items", "menu.view", "menu.help" }.Select(k => en[k])],
            menu.Select(m => m.Title));
        Assert.Equal(["menu.app.about", null, "app.settings", null, "menu.window.close", "menu.app.quit"], menu[0].Submenu!.Select(i => i.Id));
        void Check(IReadOnlyList<MenuItem> items)
        {
            Assert.False(items[0].IsSeparator);
            Assert.False(items[^1].IsSeparator);
            Assert.DoesNotContain(items.Zip(items.Skip(1)), p => p.First.IsSeparator && p.Second.IsSeparator);
            foreach (var sub in items.Where(i => i.Submenu is not null)) Check(sub.Submenu!);
        }
        foreach (var top in menu) Check(top.Submenu!);

        var view = menu[4].Submenu!;
        var popover = view.ToList().FindIndex(i => i.Id == "nav.popover");
        Assert.Equal("menu.go_to", view[popover + 1].Id);
        Assert.Equal(["nav.inbox", "nav.today", "nav.upcoming", "nav.anytime", "nav.someday", "nav.logbook", "nav.trash", null,
                "nav.tomorrow", "nav.deadlines", "nav.repeating", "nav.all_projects", "nav.logged_projects", "nav.notes"],
            view[popover + 1].Submenu!.Select(i => i.Id));
        var edit = menu[2].Submenu!.ToList();
        Assert.Equal("menu.edit.copy_as", edit[edit.FindIndex(i => i.Id == "edit.copy") + 1].Id);
    }

    // 帮助面板与工具提示

    [Fact]
    public void HelpPanelListsExactlyTheEnabledCommandsWithMenuKeys()
    {
        var localizer = new Localizer(["en"]);
        var sections = new ShortcutHelp(catalog, keymap).Sections(localizer);
        var rows = sections.SelectMany(s => s.Rows).ToList();
        Assert.Equal(catalog.Commands.Where(c => c.IsEnabled).Select(c => c.Id), rows.Select(r => r.CommandId)); // 目录顺序
        foreach (var row in rows)
        {
            Assert.Equal(localizer[$"command.{row.CommandId}"], row.Title);
            Assert.Equal(keymap.Binding(row.CommandId)?.Chords.Select(c => c.Display) ?? [], row.Keys);
        }
        Assert.Equal(localizer["group.create"], sections[0].Title);
        Assert.Equal(sections.Count, sections.Select(s => s.Group).Distinct().Count());
    }

    /// N43：三条只从快捷指令进来的命令：帮助面板的编辑组里有名字、没有键位，菜单里不出现。
    [Theory]
    [InlineData("zh-Hans", "彻底删除", "设置完成时间", "设置创建时间")]
    [InlineData("en", "Delete Immediately", "Set Completion Date", "Set Creation Date")]
    public void TheShortcutsOnlyCommandsReadInTheHelpPanelWithoutAKey(string language, params string[] titles)
    {
        string[] ids = ["todo.delete_forever", "todo.set_completion_date", "todo.set_creation_date"];
        var edit = new ShortcutHelp(catalog, keymap).Sections(new Localizer([language])).First(s => s.Group == "edit");
        foreach (var (id, title) in ids.Zip(titles))
        {
            var row = Assert.Single(edit.Rows, r => r.CommandId == id);
            Assert.Equal(title, row.Title);
            Assert.Empty(row.Keys);
        }
        Assert.DoesNotContain(Flatten(Menu(language)), i => ids.Contains(i.Id));
    }

    [Fact]
    public void TooltipShowsTitleAndSameKey()
    {
        var help = new ShortcutHelp(catalog, keymap);
        Assert.Equal("快速查找 (Ctrl+F)", help.Tooltip("nav.quick_find", new Localizer(["zh-CN"])));
        Assert.Equal("New To-Do (Ctrl+N)", help.Tooltip("todo.create", new Localizer(["en"])));
        Assert.Equal("Print…", help.Tooltip("window.print", new Localizer(["en"]))); // 没有键位时只有名称
        Assert.Equal("no.such.command", help.Tooltip("no.such.command", new Localizer(["en"])));
    }
}

/// UI16：底部工具栏的按钮、提示和置灰都由同一套命令与可用条件生成（ui-design.md §5.12）。
public class BottomToolbarTests
{
    private readonly BottomToolbar toolbar = new(new KeyDispatcher(CommandCatalog.Shared, WindowsKeymap.Standard));
    private readonly Localizer zh = new(["zh-CN"]);

    [Fact]
    public void HeadingButtonOnlyInProjectsAndDisabledButtonsKeepTheirSlot()
    {
        var inbox = toolbar.Buttons(new FocusContext(ListKind.Inbox), zh);
        Assert.Equal(["todo.create", "when.jump_start", "todo.move", "nav.quick_find"], inbox.Select(b => b.CommandId));
        Assert.Equal([true, false, false, true], inbox.Select(b => b.IsEnabled)); // 没有选中项时「开始于」「移动」置灰
        Assert.Equal("先选中一项", inbox[1].DisabledReason);
        Assert.Null(inbox[0].DisabledReason);
        Assert.Equal("快速查找 (Ctrl+F)", inbox[3].Tooltip);

        var project = toolbar.Buttons(new FocusContext(ListKind.Project, SelectionCount: 2), zh);
        Assert.Equal(BottomToolbar.CommandIds, project.Select(b => b.CommandId));
        Assert.All(project, b => Assert.True(b.IsEnabled));
    }

    [Theory]
    [InlineData(ListKind.Logbook)]
    [InlineData(ListKind.Trash)]
    public void NewToDoIsGreyInLogbookAndTrash(ListKind view) =>
        Assert.False(toolbar.Buttons(new FocusContext(view, SelectionCount: 1), zh).First(b => b.CommandId == "todo.create").IsEnabled);
}
