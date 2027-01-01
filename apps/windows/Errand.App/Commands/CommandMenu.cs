// 菜单从命令目录生成（UI07）。这里只有结构（标题、命令 ID、键位文字、子菜单），WinUI 的 MenuFlyout 由外壳照着建。
// 菜单项上的键位只显示、不注册成加速键：所有按键先经过 KeyDispatcher，否则框架会在输入法和文本框之前直接触发命令。
// 移植自 apps/macos/Sources/ErrandCommands/CommandMenu.swift（CommandMenuBuilder）和 MarkdownCommands.swift 的菜单分组。
namespace Errand.App.Commands;

/// 一个菜单项；`Separator` 是分隔线。
/// <param name="Id">命令 ID，或不属于任何命令的标准项的资源键；顶层菜单没有。</param>
/// <param name="Title">显示的标题。</param>
/// <param name="KeyText">右侧显示的键位；没有为空串。</param>
/// <param name="Tooltip">工具提示；只有命令有。</param>
/// <param name="Submenu">子菜单；没有为 null。</param>
public sealed record MenuItem(string? Id, string Title, string KeyText = "", string? Tooltip = null, IReadOnlyList<MenuItem>? Submenu = null)
{
    public static readonly MenuItem Separator = new(null, "");
    public bool IsSeparator => ReferenceEquals(this, Separator);
}

public sealed class CommandMenuBuilder(CommandCatalog catalog, WindowsKeymap keymap, Localizer localizer)
{
    /// 每个顶层菜单收哪些分组，以及额外放进来的窗口类命令；Last 是菜单最后单独一段（文件 › 打印…）。
    private sealed record MenuSpec(string TitleKey, string[] Groups, string[] Extra, string[] Last);

    private static readonly MenuSpec[] Menus =
    [
        new("menu.file", ["create"], ["window.new"], ["window.print"]),
        new("menu.edit", ["edit", "select"], [], []),
        // 转换为项目、转换为笔记、显示简介在 Things 的 Items 菜单里（文章 2803577、8453951），目录里它们属于编辑组。
        new("menu.items", ["move", "dates", "tags"], ["todo.get_info", "todo.convert", "todo.convert_to_note", "note.convert_to_todo"], []),
        new("menu.view", ["navigate"], ["window.toggle_sidebar", "window.toggle_toolbar", "view.toggle_later"], []),
        new("menu.help", [], ["help.shortcuts"], []),
    ];

    /// 显示 › 前往（N29）：侧边栏的列表，再是平时不显示、只能搜到的那几个。两段之间一条分隔线。
    private static readonly string[][] GoTo =
    [
        ["nav.inbox", "nav.today", "nav.upcoming", "nav.anytime", "nav.someday", "nav.logbook", "nav.trash"],
        ["nav.tomorrow", "nav.deadlines", "nav.repeating", "nav.all_projects", "nav.logged_projects", "nav.notes"],
    ];

    /// 应用菜单里的命令（设置），以及不属于任何命令的标准项。Mac 的「隐藏」（⌘H）Windows 没有。
    private static readonly string[] AppMenuCommands = ["app.settings"];

    /// 不单独放进菜单的命令：「修改重复规则」就是「重复…」；「更新重复规则」只在改日期的询问框里（N27）；
    /// N43 的三条在 Mac 上只从快捷指令进来。
    public static IReadOnlySet<string> NotInMenu { get; } = new HashSet<string>
    {
        "repeat.edit", "repeat.reschedule", "todo.delete_forever", "todo.set_completion_date", "todo.set_creation_date",
    };

    /// 编辑 ▸ 拷贝为（N26、N30）：这些命令收进子菜单，用子菜单里的短标题。
    internal static readonly IReadOnlyDictionary<string, string> CopyAs = new Dictionary<string, string>
    {
        ["edit.copy_text"] = "menu.edit.copy_as.text", ["edit.copy_json"] = "menu.edit.copy_as.json", ["edit.copy_link"] = "menu.edit.copy_as.link",
    };

    /// 编辑 ▸ 在文本中查找：只查正在编辑的这条备注。
    private static readonly string[] FindInText =
        ["menu.find_in_text", "menu.find_replace_in_text", "menu.find_next", "menu.find_previous"];

    /// 编辑 ▸ Markdown（J2）：标题、行内样式、块和列表、代码和链接、缩进，之间放分隔线。只改正在编辑的备注，不是核心命令。
    private static readonly string[][] Markdown =
    [
        ["markdown.heading1", "markdown.heading2", "markdown.heading3", "markdown.heading4", "markdown.heading5", "markdown.heading6"],
        ["markdown.bold", "markdown.italic", "markdown.highlight", "markdown.strike"],
        ["markdown.quote", "markdown.bullet_list", "markdown.numbered_list", "markdown.task_list", "markdown.complete_task", "markdown.cancel_task"],
        ["markdown.code", "markdown.code_block", "markdown.link"],
        ["markdown.indent", "markdown.outdent"],
    ];

    /// 菜单里不属于命令目录的全部资源键。
    public static IReadOnlyList<string> MenuTitleKeys { get; } =
    [
        .. Menus.Select(m => m.TitleKey), "menu.app.about", "menu.window.close", "menu.app.quit",
        "menu.edit.copy_as", .. CopyAs.Values, "menu.go_to", "menu.markdown", .. Markdown.SelectMany(g => g), .. FindInText,
    ];

    public IReadOnlyList<MenuItem> BuildMainMenu(string appName)
    {
        List<MenuItem> main =
        [
            new(null, appName, Submenu:
            [
                new("menu.app.about", $"{localizer["menu.app.about"]} {appName}"),
                MenuItem.Separator,
                .. AppMenuCommands.Select(Item),
                MenuItem.Separator,
                new("menu.window.close", localizer["menu.window.close"]),
                new("menu.app.quit", $"{localizer["menu.app.quit"]} {appName}"),
            ]),
        ];
        HashSet<string> placed = [.. Menus.SelectMany(m => m.Extra.Concat(m.Last)), .. AppMenuCommands, .. GoTo.SelectMany(s => s), .. NotInMenu];
        foreach (var spec in Menus)
        {
            List<IReadOnlyList<MenuItem>> sections =
                [.. spec.Groups.Select(group => GroupItems(catalog.Commands.Where(c => c.Group == group && c.IsEnabled && !placed.Contains(c.Id))))];
            // 编辑 ▸ 在文本中查找、Markdown（J2）：发给有焦点的备注，焦点不在备注里时置灰。
            if (spec.TitleKey == "menu.edit")
                sections.Add([.. FindInText.Select(Standard), Titled("menu.markdown", Joined(Markdown.Select(g => g.Select(Standard))))]);
            foreach (var part in new[] { spec.Extra, spec.Last })
                sections.Add([.. part.Where(id => catalog[id] is { IsEnabled: true }).Select(Item)]);
            main.Add(new MenuItem(null, localizer[spec.TitleKey], Submenu: Joined(sections)));
        }
        return main;
    }

    /// 一个分组的命令；拷贝为的几条收进子菜单，放在第一次用到的位置（「拷贝」下面）；「前往」跟在导航弹窗后面。
    private List<MenuItem> GroupItems(IEnumerable<CommandSpec> commands)
    {
        List<MenuItem> items = [], copyAs = [];
        foreach (var id in commands.Select(c => c.Id))
        {
            if (!CopyAs.ContainsKey(id)) items.Add(Item(id));
            else
            {
                if (copyAs.Count == 0) items.Add(Titled("menu.edit.copy_as", copyAs));
                copyAs.Add(Item(id));
            }
            if (id == "nav.popover") items.Add(Titled("menu.go_to", Joined(GoTo.Select(s => s.Select(Item)))));
        }
        return items;
    }

    /// 非空的段之间放一条分隔线。
    private static IReadOnlyList<MenuItem> Joined(IEnumerable<IEnumerable<MenuItem>> sections)
    {
        List<MenuItem> items = [];
        foreach (var section in sections.Select(s => s.ToList()).Where(s => s.Count > 0))
        {
            if (items.Count > 0) items.Add(MenuItem.Separator);
            items.AddRange(section);
        }
        return items;
    }

    private MenuItem Titled(string key, IReadOnlyList<MenuItem> submenu) => new(key, localizer[key], Submenu: submenu);

    private MenuItem Standard(string key) => new(key, localizer[key]);

    private MenuItem Item(string id) => new(
        id,
        localizer[CopyAs.GetValueOrDefault(id) ?? catalog[id]?.ResourceKey ?? id],
        keymap.Binding(id) is { IsGlobal: false } binding ? binding.Chords[0].Display : "",
        new ShortcutHelp(catalog, keymap).Tooltip(id, localizer));
}
