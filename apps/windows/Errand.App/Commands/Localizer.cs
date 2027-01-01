// 按资源键查文案（requirements.md §6 第 6 条、design.md §2 第 5 点：核心只给资源键，文案在平台层）。
// 移植自 apps/macos/Sources/ErrandCommands/Localizer.swift，读同一份 Localization/*.json。
// 回退顺序：BCP 47 具体区域 → 去掉最右边的子标签 → … → 语言 → 英文。逐键回退；连英文都没有时显示资源键本身。
using System.Globalization;
using System.Text.Json;

namespace Errand.App.Commands;

public sealed class Localizer
{
    private readonly IReadOnlyDictionary<string, IReadOnlyDictionary<string, string>> tables;

    public IReadOnlyList<string> Chain { get; }

    public Localizer(IEnumerable<string> languages, IReadOnlyDictionary<string, IReadOnlyDictionary<string, string>>? tables = null)
    {
        this.tables = tables ?? BundledTables;
        Chain = FallbackChain(languages);
    }

    /// 跟随系统的界面语言（与区域格式独立）。.NET 只给一种；Windows 的首选语言列表要 WinRT，由外壳读了交给构造函数。
    public static Localizer System => new([CultureInfo.CurrentUICulture.Name]);

    public string this[string key]
    {
        get
        {
            foreach (var tag in Chain)
                if (tables.TryGetValue(tag, out var table) && table.TryGetValue(key, out var text)) return text;
            return key;
        }
    }

    public static IReadOnlyList<string> FallbackChain(IEnumerable<string> languages)
    {
        List<string> chain = [];
        void Add(string tag)
        {
            if (!chain.Contains(tag)) chain.Add(tag);
        }
        foreach (var raw in languages)
        {
            var parts = raw.Replace('_', '-').Split('-', StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length == 0) continue;
            Add(string.Join('-', parts));
            // zh-CN、zh-TW 没写书写系统时补上，否则 zh-CN 会跳过 zh-Hans 表。
            if (parts[0] == "zh" && parts.Length >= 2 && ChineseScript.TryGetValue(parts[1], out var script))
            {
                Add($"zh-{script}");
                Add("zh");
                continue;
            }
            for (var count = parts.Length - 1; count > 0; count--) Add(string.Join('-', parts[..count]));
        }
        Add("en");
        return chain;
    }

    private static readonly Dictionary<string, string> ChineseScript = new()
    {
        ["CN"] = "Hans", ["SG"] = "Hans", ["MY"] = "Hans", ["TW"] = "Hant", ["HK"] = "Hant", ["MO"] = "Hant",
    };

    /// 首批中英文，随程序集打包。
    public static IReadOnlyDictionary<string, IReadOnlyDictionary<string, string>> BundledTables { get; } =
        new[] { "en", "zh-Hans" }.ToDictionary(
            tag => tag,
            tag => (IReadOnlyDictionary<string, string>)BundledJson.Load<Dictionary<string, string>>($"Localization/{tag}.json"));
}

/// 快速跳转（ui-design.md §5.13，与 Things 的 View → Go To 一致）的资源键。
public static class QuickJumpKeys
{
    public static IReadOnlyList<string> All { get; } =
    [
        "jump.tomorrow", "jump.deadlines", "jump.repeating", "jump.all_projects", "jump.logged_projects", "jump.notes",
        // N65：外部源不占侧边栏，入口在快速查找里（Jira／Teams／日历）。
        "jump.jira", "jump.teams", "jump.calendar",
        "jump.settings",
    ];
}

/// 嵌在程序集里的 JSON（Errand.App.csproj 链接的共用文件）。
internal static class BundledJson
{
    internal static T Load<T>(string name, JsonSerializerOptions? options = null)
    {
        using var stream = typeof(BundledJson).Assembly.GetManifestResourceStream(name)
                           ?? throw new InvalidOperationException($"{name} missing from Errand.App");
        return JsonSerializer.Deserialize<T>(stream, options) ?? throw new InvalidOperationException($"{name} is empty");
    }
}
