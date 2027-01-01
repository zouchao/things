using System.Text;

namespace Errand.App.Tests;

/// 从 Mac 的 Swift 原实现导出的基准（Fixtures/dump-mac-commands.swift）。
internal static class MacFixtures
{
    /// 一条 Mac 键位在各种焦点下的分派结果。
    internal sealed record DispatchRow(string Command, string MacKey, IReadOnlyDictionary<string, string> Results);

    internal static IReadOnlyList<DispatchRow> Dispatch()
    {
        var table = Table("mac-dispatch.tsv");
        return [.. table.Skip(1).Select(r => new DispatchRow(r[0], r[1],
            table[0].Skip(2).Zip(r.Skip(2)).ToDictionary(p => p.First, p => p.Second)))];
    }

    internal static IReadOnlyList<string[]> Table(string name)
    {
        using var stream = typeof(MacFixtures).Assembly.GetManifestResourceStream(name)
                           ?? throw new FileNotFoundException(name);
        return [.. new StreamReader(stream).ReadToEnd().ReplaceLineEndings("\n").TrimEnd('\n').Split('\n').Select(l => l.Split('\t'))];
    }

    /// "ff76 ff9e" → "ｶﾞ"
    internal static string FromHex(string hex) =>
        string.Concat(hex.Split(' ', StringSplitOptions.RemoveEmptyEntries).Select(h => new Rune(Convert.ToInt32(h, 16)).ToString()));

    internal static string ToHex(string text) => string.Join(" ", text.EnumerateRunes().Select(r => r.Value.ToString("x")));
}
