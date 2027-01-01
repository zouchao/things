using Errand.App.Commands;
using static Errand.App.Commands.DispatchResult;

namespace Errand.App.Tests;

/// 同一条命令按各自平台的键位按下去，在同一种焦点下，C# 与 Swift 的分派结果相同。
/// 期望值是 Swift 原实现跑出来的（Fixtures/dump-mac-commands.swift），不是手抄的。
public class MacParityTests
{
    private readonly KeyDispatcher dispatcher = new(CommandCatalog.Shared, WindowsKeymap.Standard);

    private static readonly FocusContext One = new(ListKind.Inbox, SelectionCount: 1);

    private static readonly Dictionary<string, FocusContext> Focuses = new()
    {
        ["list"] = One,
        ["sidebar"] = One with { ListFocused = false },
        ["text"] = One with { IsTextEditing = true },
        ["text_outside_list"] = One with { ListFocused = false, IsTextEditing = true },
        ["composing"] = One with { IsTextEditing = true, IsComposing = true },
        ["popover"] = One with { Popover = PopoverKind.Move },
        ["popover_text"] = One with { IsTextEditing = true, Popover = PopoverKind.QuickFind },
        ["popover_composing"] = One with { IsTextEditing = true, IsComposing = true, Popover = PopoverKind.QuickFind },
    };

    /// 只有 Ctrl+Alt+↑/↓ 结果不同：Mac 上「移到顶部」（⌥⌘↑）和「侧边栏上一项」（⌃⌥⌘↑）是两个键，
    /// Windows 上是同一个（§7）。列表层认领时是前者，列表层够不着时是后者。
    private static readonly Dictionary<string, string> SharedChord = new()
    {
        ["todo.move_top"] = "nav.sidebar_prev", ["nav.sidebar_prev"] = "todo.move_top",
        ["todo.move_bottom"] = "nav.sidebar_next", ["nav.sidebar_next"] = "todo.move_bottom",
    };

    [Fact]
    public void EveryCommandDispatchesLikeTheMacInEveryFocus()
    {
        var rows = MacFixtures.Dispatch().ToDictionary(r => r.Command);
        var compared = 0;
        foreach (var row in rows.Values)
        {
            if (row.Results.Values.Contains("global"))
            {
                Assert.True(WindowsKeymap.Standard.Binding(row.Command)!.IsGlobal, row.Command);
                continue;
            }
            if (row.Command == "window.print") continue; // Windows 没有键位，见 KeyDispatcherTests
            var chord = Assert.Single(WindowsKeymap.Standard.Binding(row.Command)!.Chords);
            Assert.Equal(Focuses.Keys.Order(), row.Results.Keys.Order());
            foreach (var (focus, mac) in row.Results)
            {
                var expected = mac;
                if (SharedChord.TryGetValue(row.Command, out var other))
                {
                    var (list, window) = row.Command.StartsWith("todo.") ? (mac, rows[other].Results[focus]) : (rows[other].Results[focus], mac);
                    expected = list == "unhandled" ? window : list;
                }
                Assert.Equal((row.Command, focus, expected),
                    (row.Command, focus, Describe(dispatcher.Dispatch(new KeyPress(chord.Key, chord.Modifiers), Focuses[focus]))));
                compared++;
            }
        }
        Assert.Equal((rows.Count - 2) * Focuses.Count, compared); // 除了 quick_add.autofill 和 window.print
    }

    private static string Describe(DispatchResult result) => result switch
    {
        Composing => "composing",
        Text => "text",
        Popover => "popover",
        List => "list",
        Perform(var id, var layer) => $"perform {id} {(layer == CommandScope.TextEditing ? "text_editing" : layer.ToString().ToLowerInvariant())}",
        Disabled(var id, var reason) => $"disabled {id} {reason.RawValue}",
        TypeTravel(var text) => $"type_travel {text}",
        Unhandled => "unhandled",
        _ => throw new InvalidOperationException(result.ToString()),
    };

    /// 每条命令在每种列表、选中数、选中内容下的禁用原因（菜单、工具栏用的那套）。这里没有任何例外。
    [Fact]
    public void EveryCommandIsAvailableExactlyWhenItIsOnTheMac()
    {
        var table = MacFixtures.Table("mac-availability.tsv");
        var contexts = table[0].Skip(1).Select(name => (name, context: Context(name))).ToList();
        Assert.Equal(CommandCatalog.Shared.Commands.Select(c => c.Id), table.Skip(1).Select(r => r[0])); // 不一致就重跑导出脚本
        foreach (var row in table.Skip(1))
        foreach (var ((name, context), mac) in contexts.Zip(row.Skip(1)))
            Assert.Equal((row[0], name, mac), (row[0], name, dispatcher.DisabledReason(row[0], context)?.RawValue ?? "-"));
    }

    private static FocusContext Context(string name)
    {
        var parts = name.Split('/');
        var context = new FocusContext(Enum.Parse<ListKind>(parts[0], ignoreCase: true), SelectionCount: int.Parse(parts[1]));
        return parts.ElementAtOrDefault(2) switch
        {
            null => context,
            "copied" => context with { PasteboardHasItems = true },
            "notes" => context with { SelectionIsAllNotes = true },
            "repeat_copy" => context with { RepeatUnavailable = RepeatUnavailable.RepeatCopy },
            "inside_repeating_project" => context with { RepeatUnavailable = RepeatUnavailable.InsideRepeatingProject },
            "quick_entry" => context with { IsQuickEntryOpen = true },
            "templates" => context with { SelectionIsAllTemplates = true },
            "to_project" => context with { CanConvertToProject = true },
            "to_note" => context with { CanConvertToNote = true },
            "nothing_to_print" => context with { HasNothingToPrint = true },
            var other => throw new InvalidOperationException(other),
        };
    }

    [Fact]
    public void EveryDisabledReasonHasTextInBothLanguages()
    {
        foreach (var reason in Enum.GetValues<DisabledReason>())
        foreach (var language in new[] { "en", "zh-Hans" })
            Assert.True(Localizer.BundledTables[language].ContainsKey(reason.ResourceKey), $"{language} {reason.ResourceKey}");
    }
}
