using System.Globalization;
using Errand.App.Commands;

namespace Errand.App.Tests;

/// requirements.md §6 第 6 条：命令名、菜单项按资源键查文案，BCP 47「具体区域 → 语言 → 英文」回退。
/// 译自 apps/macos/Tests/ErrandCommandsTests/LocalizerTests.swift。
public class LocalizerTests
{
    private static readonly Dictionary<string, IReadOnlyDictionary<string, string>> Tables = new()
    {
        ["en"] = new Dictionary<string, string>
        {
            ["command.todo.create"] = "New To-Do", ["command.app.settings"] = "Settings…", ["only.en"] = "English",
        },
        ["en-GB"] = new Dictionary<string, string> { ["command.todo.create"] = "New To-Do (GB)" },
        ["zh-Hans"] = new Dictionary<string, string> { ["command.todo.create"] = "新建任务" },
        ["zh-Hant-TW"] = new Dictionary<string, string> { ["command.todo.create"] = "新增待辦" },
    };

    [Fact]
    public void ChainDropsSubtagsFromRightThenEnglish()
    {
        Assert.Equal(["zh-Hant-TW", "zh-Hant", "zh", "en"], Localizer.FallbackChain(["zh-Hant-TW"]));
        Assert.Equal(["en-GB", "en"], Localizer.FallbackChain(["en-GB"]));
        Assert.Equal(["fr-CA", "fr", "zh-CN", "zh-Hans", "zh", "en"], Localizer.FallbackChain(["fr-CA", "zh-CN"]));
    }

    [Fact]
    public void ChineseRegionsWithoutScriptInferTheScript()
    {
        Assert.Equal(["zh-CN", "zh-Hans", "zh", "en"], Localizer.FallbackChain(["zh-CN"]));
        Assert.Equal(["zh-SG", "zh-Hans", "zh", "en"], Localizer.FallbackChain(["zh-SG"]));
        Assert.Equal(["zh-TW", "zh-Hant", "zh", "en"], Localizer.FallbackChain(["zh-TW"]));
        Assert.Equal(["zh-HK", "zh-Hant", "zh", "en"], Localizer.FallbackChain(["zh_HK"])); // POSIX 下划线也认
    }

    [Fact]
    public void RegionTableWinsThenLanguageThenEnglish()
    {
        Assert.Equal("New To-Do (GB)", new Localizer(["en-GB"], Tables)["command.todo.create"]);
        Assert.Equal("New To-Do", new Localizer(["en-AU"], Tables)["command.todo.create"]);
        Assert.Equal("新增待辦", new Localizer(["zh-Hant-TW"], Tables)["command.todo.create"]);
        Assert.Equal("新建任务", new Localizer(["zh-CN"], Tables)["command.todo.create"]);
        Assert.Equal("New To-Do", new Localizer(["fr-FR"], Tables)["command.todo.create"]);
    }

    [Fact]
    public void MissingKeyFallsBackPerKeyAndFinallyShowsTheKey()
    {
        var zh = new Localizer(["zh-Hans"], Tables);
        Assert.Equal("English", zh["only.en"]); // 缺一个键只回退这个键，不是整张表
        Assert.Equal("no.such.key", zh["no.such.key"]); // 连英文都没有就显示键本身
    }

    [Fact]
    public void BundledTablesCoverEveryCatalogKeyInChineseAndEnglish()
    {
        var catalog = CommandCatalog.Shared;
        string[] keys =
        [
            .. catalog.Commands.Select(c => c.ResourceKey),
            .. catalog.Commands.Select(c => $"group.{c.Group}").Distinct(),
            .. CommandMenuBuilder.MenuTitleKeys,
            .. QuickJumpKeys.All,
        ];
        foreach (var language in new[] { "en", "zh-Hans" })
            Assert.Empty(keys.Where(k => !Localizer.BundledTables[language].ContainsKey(k)).Select(k => $"{language} is missing {k}"));
        Assert.Equal("完成", new Localizer(["zh-CN"])["command.todo.complete"]);
        Assert.Equal("Complete", new Localizer(["en-US"])["command.todo.complete"]);
    }

    /// Windows 独有：.NET 的固定区域（InvariantCulture）名字是空串，不能让回退链断掉。
    [Fact]
    public void AnEmptyLanguageTagIsSkipped()
    {
        Assert.Equal(["en"], Localizer.FallbackChain([""]));
        Assert.Equal(["en"], Localizer.FallbackChain([]));
    }

    /// 跟随系统界面语言；Windows 给的名字不带书写系统（zh-CN）。
    [Fact]
    public void SystemFollowsTheUICulture()
    {
        var before = CultureInfo.CurrentUICulture;
        try
        {
            CultureInfo.CurrentUICulture = new CultureInfo("zh-CN");
            Assert.Equal("完成", Localizer.System["command.todo.complete"]);
        }
        finally
        {
            CultureInfo.CurrentUICulture = before;
        }
    }

    /// 与 Mac 读同一份文件：两种语言的键完全一致。
    [Fact]
    public void BundledTablesHaveTheSameKeys() =>
        Assert.Equal(Localizer.BundledTables["en"].Keys.Order(), Localizer.BundledTables["zh-Hans"].Keys.Order());
}
