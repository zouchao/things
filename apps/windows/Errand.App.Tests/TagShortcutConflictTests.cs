using System.Text.Json;
using Errand.App.Commands;
using Errand.App.Store;
using static Errand.App.Commands.TagShortcutConflict;

namespace Errand.App.Tests;

/// 设标签快捷键时的冲突检测（N77）：期望值在 core/fixtures/keymap/tag_shortcut_conflicts.json，
/// Mac 的 TagShortcutConflictTests.swift 跑同一份。
public class TagShortcutConflictTests
{
    private sealed record StandardCase(string Input, string[] Windows);
    private sealed record Binding(string Command, string Combination, string Key, bool Shift, bool Global = false);
    private sealed record RuleCase(string Input, string[] Expected);
    private sealed record RuleCases(Binding[] Bindings, RuleCase[] Cases);
    private sealed record Fixture(string Editing, TagInfo[] Tags, StandardCase[] Standard, RuleCases Rule);

    private static readonly Fixture Shared = Load();

    private readonly KeyDispatcher dispatcher = new(CommandCatalog.Shared, WindowsKeymap.Standard);

    private static Fixture Load()
    {
        using var stream = typeof(TagShortcutConflictTests).Assembly.GetManifestResourceStream("tag_shortcut_conflicts.json")!;
        return JsonSerializer.Deserialize<Fixture>(stream, JsonSerializerOptions.Web)!;
    }

    /// 能当快捷键的可打印 ASCII（空格不行）。
    private static IEnumerable<string> Printable => Enumerable.Range(0x21, 0x7E - 0x21 + 1).Select(c => ((char)c).ToString());

    private static string[] Describe(IEnumerable<TagShortcutConflict> conflicts) =>
    [
        .. conflicts.Select(c => c switch
        {
            Command(var id, var combination, _) => $"{combination.ToString().ToLowerInvariant()} {id}",
            Tag(var id) => $"tag {id}",
            _ => throw new InvalidOperationException(c.ToString()),
        }),
    ];

    private static string[] Conflicts(string input, KeyDispatcher dispatcher) =>
        Describe(dispatcher.TagShortcutConflicts(input, Shared.Editing, Shared.Tags));

    [Fact]
    public void TheSharedCasesUnderTheWindowsKeymap()
    {
        Assert.NotEmpty(Shared.Standard);
        foreach (var c in Shared.Standard) Assert.Equal((c.Input, string.Join("; ", c.Windows)), (c.Input, string.Join("; ", Conflicts(c.Input, dispatcher))));
    }

    /// 同样的绑定、同样的输入，两端的结果逐条相同（Swift 那边跑同一段）。
    [Fact]
    public void TheSharedRuleCases()
    {
        var keymap = new WindowsKeymap([.. Shared.Rule.Bindings.Select(b => new KeyBinding(b.Command, Key.Character(b.Key),
            Enum.Parse<TagShortcutCombination>(b.Combination, ignoreCase: true).Modifiers | (b.Shift ? Modifiers.Shift : Modifiers.None), b.Global))]);
        var rule = new KeyDispatcher(CommandCatalog.Shared, keymap);
        Assert.NotEmpty(Shared.Rule.Cases);
        foreach (var c in Shared.Rule.Cases) Assert.Equal((c.Input, string.Join("; ", c.Expected)), (c.Input, string.Join("; ", Conflicts(c.Input, rule))));
    }

    /// Windows 的冲突一个不多一个不少：都是 Ctrl+Alt 的筛选，Alt + 字符没有被任何命令占用。
    [Fact]
    public void TheWholeWindowsConflictSet()
    {
        var found = Printable.Select(c => (c, hits: Describe(dispatcher.TagShortcutConflicts(c, "t", [])))).Where(x => x.hits.Length > 0)
            .ToDictionary(x => x.c, x => string.Join("; ", x.hits));
        var expected = new Dictionary<string, string>
        {
            ["n"] = "filter project.create", ["k"] = "filter todo.cancel", ["v"] = "filter todo.move_copied_here",
            ["t"] = "filter tags.window", ["b"] = "filter window.toggle_toolbar",
            ["."] = "filter deadline.next_day", [","] = "filter deadline.prev_day",
            [">"] = "filter deadline.next_week", ["<"] = "filter deadline.prev_week",
        };
        foreach (var letter in "nkvtb") expected[char.ToUpperInvariant(letter).ToString()] = expected[letter.ToString()];
        Assert.Equal(expected.OrderBy(p => p.Key, StringComparer.Ordinal), found.OrderBy(p => p.Key, StringComparer.Ordinal));
    }

    /// 提示里写的是真要按的键。
    [Theory]
    [InlineData("N", "Ctrl+Alt+N")]
    [InlineData(">", "Ctrl+Alt+Shift+.")]
    public void TheChordIsTheOneTheUserPresses(string shortcut, string display)
    {
        var hit = Assert.IsType<Command>(Assert.Single(dispatcher.TagShortcutConflicts(shortcut, "t", [])));
        Assert.Equal(display, hit.Chord.Display);
    }

    /// 检测和真的路由器一致：报冲突的组合到不了标签处理，没报的都到得了。
    [Fact]
    public void ItAgreesWithTheRouter()
    {
        foreach (var c in Printable)
        {
            var hits = dispatcher.TagShortcutConflicts(c, "t", []);
            foreach (var combination in Enum.GetValues<TagShortcutCombination>())
            {
                var reached = false;
                var router = new CommandRouter(dispatcher, () => new FocusContext(ListKind.Anytime, SelectionCount: 1), _ => { }, _ => { })
                {
                    Unclaimed = _ => reached = true,
                };
                var chord = combination.Chord(c);
                router.Route(new KeyPress(chord.Key, chord.Modifiers));
                Assert.Equal((c, combination, !hits.OfType<Command>().Any(h => h.Combination == combination)), (c, combination, reached));
            }
        }
    }
}
