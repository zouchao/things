// 备注的 Markdown 识别（J2、T30，Things 的 Markdown Guide）：边写边渲染，语法字符一直显示（变淡，不隐藏），
// 只设文字属性，绝不改字。存的仍是纯文本，搜索、导出、同步都按原文。
// 规则是按行的、宽松的（没有空行也能开列表、`::高亮::`、`- [~]`、未闭合的代码块一直到末尾），和 CommonMark 不一样。
// 范围是 UTF-16 的。行只按 `\n` 分：WinUI 的文本框里换行是 `\r`，交进来之前要换成 `\n`（两者等长，位置不变）。
// 移植自 apps/macos/Sources/ErrandList/MarkdownStyler.swift 的识别部分；按样式排字由外壳（A2w）做。
using System.Text.RegularExpressions;
using Errand.App.Platform;
using Errand.App.Store;

namespace Errand.App.Lists;

public closed record MarkdownKind
{
    public sealed record Heading(int Level) : MarkdownKind;
    public sealed record Bold : MarkdownKind;
    public sealed record Italic : MarkdownKind;
    public sealed record BoldItalic : MarkdownKind;
    public sealed record Highlight : MarkdownKind;
    public sealed record Strike : MarkdownKind;
    public sealed record Quote : MarkdownKind;
    public sealed record ListMarker : MarkdownKind;
    public sealed record TaskDone : MarkdownKind;
    public sealed record TaskCanceled : MarkdownKind;
    public sealed record Code : MarkdownKind;
    public sealed record CodeBlock : MarkdownKind;
    public sealed record Rule : MarkdownKind;
    public sealed record Link(string Target) : MarkdownKind;
    /// 语法字符（`#`、`**`、`::`、`[`…）：变淡。
    public sealed record Syntax : MarkdownKind;
}

public readonly record struct MarkdownRun(MarkdownKind Kind, TextRange Range);

public static partial class MarkdownStyler
{
    private const string Fence = "```";

    /// 全文里每种样式的范围（UTF-16）。语法字符另出一段 `Syntax`。
    public static IReadOnlyList<MarkdownRun> Runs(string text)
    {
        List<MarkdownRun> runs = [];
        var inFence = false;
        foreach (var line in Lines(text))
        {
            var content = text.Substring(line.Location, line.Length);
            var fence = IsFence(content);
            if (fence || inFence) runs.Add(new(new MarkdownKind.CodeBlock(), line));
            else runs.AddRange(Block(content).Select(run => run with { Range = run.Range with { Location = run.Range.Location + line.Location } }));
            inFence ^= fence;
        }
        return runs;
    }

    /// 每个代码块的整个范围：从开头的 ``` 到结尾的 ```（含中间的换行），没关上的到全文末尾。
    /// 编辑器按它画一整块圆角底（K1，Things）。
    public static IReadOnlyList<TextRange> CodeBlocks(string text)
    {
        List<TextRange> blocks = [];
        int? start = null;
        foreach (var line in Lines(text))
        {
            if (!IsFence(text.Substring(line.Location, line.Length))) continue;
            if (start is { } open)
            {
                blocks.Add(new(open, line.End - open));
                start = null;
            }
            else
            {
                start = line.Location;
            }
        }
        if (start is { } last) blocks.Add(new(last, text.Length - last));
        return blocks;
    }

    private static bool IsFence(string line) => line.Trimmed().StartsWith(Fence, StringComparison.Ordinal);

    /// `location` 处的字在代码里（行内代码或代码块）：智能引号、破折号在那里关掉（Things 一样）。
    public static bool IsInCode(string text, int location) => Runs(text).Any(run => run.Kind switch
    {
        MarkdownKind.Code => location >= run.Range.Location && location < run.Range.End,
        MarkdownKind.CodeBlock => location >= run.Range.Location && location <= run.Range.End,
        _ => false,
    });

    /// 每一行的范围（不含换行符）。
    internal static IEnumerable<TextRange> Lines(string text)
    {
        var start = 0;
        while (true)
        {
            var end = text.IndexOf('\n', start);
            yield return new(start, (end < 0 ? text.Length : end) - start);
            if (end < 0) yield break;
            start = end + 1;
        }
    }

    [GeneratedRegex(@"^(#{1,6}) +\S")]
    private static partial Regex HeadingLine { get; }

    // 末尾可以带一个换行符（ICU 的 `$`）：Windows 的文字里每行后面常留着 `\r`。
    [GeneratedRegex(@"^ {0,3}(?:-{3,}|\*{3,}) *(?:\r\n|[\n\v\f\r\u0085\u2028\u2029])?\z")]
    private static partial Regex RuleLine { get; }

    [GeneratedRegex(@"^ *(> ?)")]
    private static partial Regex QuoteLine { get; }

    /// 列表符号（`-`、`*`、`+`、`•`、`1.`、`1)`），后面可跟任务框 `[ ]`、`[x]`、`[~]`。
    [GeneratedRegex(@"^( *)([-*+•]|\d{1,9}[.)]) +(\[([ xX~])\] +)?")]
    internal static partial Regex ListLine { get; }

    private static IEnumerable<MarkdownRun> Block(string line)
    {
        TextRange whole = new(0, line.Length);
        if (RuleLine.IsMatch(line)) return [new(new MarkdownKind.Rule(), whole), Syntax(whole)];
        if (HeadingLine.Match(line) is { Success: true } heading)
        {
            var level = heading.Groups[1].Length;
            return [new(new MarkdownKind.Heading(level), whole), Syntax(new(0, level + 1)), .. Inline(line, level + 1)];
        }
        List<MarkdownRun> runs = [];
        var body = 0;
        if (QuoteLine.Match(line) is { Success: true } quote)
        {
            runs.AddRange([new(new MarkdownKind.Quote(), whole), Syntax(new(quote.Groups[1].Index, quote.Groups[1].Length))]);
            body = quote.Length;
        }
        else if (ListLine.Match(line) is { Success: true } list)
        {
            body = list.Length;
            runs.Add(new(new MarkdownKind.ListMarker(), new(list.Groups[2].Index, body - list.Groups[2].Index)));
            TextRange rest = new(body, line.Length - body);
            if (list.Groups[4].Value is "x" or "X") runs.Add(new(new MarkdownKind.TaskDone(), rest));
            else if (list.Groups[4].Value == "~") runs.Add(new(new MarkdownKind.TaskCanceled(), rest));
        }
        return runs.Concat(Inline(line, body));
    }

    private static MarkdownRun Syntax(TextRange range) => new(new MarkdownKind.Syntax(), range);

    // 行内

    /// 一对标记包住的内容：按优先顺序试，先认出来的占住那段字，后面的规则不再看那里。
    /// `Open`、`Close`：开头、结尾的语法字符各几个。
    private sealed record InlineRule(Regex Pattern, Func<Match, MarkdownKind> Kind, int Open, Func<Match, int> Close)
    {
        public InlineRule(Regex pattern, MarkdownKind kind, int mark) : this(pattern, _ => kind, mark, _ => mark) { }
    }

    /// `*` 可以夹在字中间（CommonMark，`中**文**字` 也算）；`_` 只在 ASCII 词边界上，`file_name` 不算斜体，
    /// 中文挨着 `_` 照样算（\w 包括汉字，不能用它当边界）。
    [GeneratedRegex(@"`[^`\n]+`")]
    private static partial Regex CodeSpan { get; }
    [GeneratedRegex(@"\[([^\]\n]+)\]\(([^)\s]*)\)")]
    private static partial Regex LinkSpan { get; }
    [GeneratedRegex(@"(?<!\*)\*\*\*(?![\s*])[^\n]*?(?<![\s*])\*\*\*(?!\*)")]
    private static partial Regex StarBoldItalic { get; }
    [GeneratedRegex(@"(?<!\*)\*\*(?![\s*])[^\n]*?(?<![\s*])\*\*(?!\*)")]
    private static partial Regex StarBold { get; }
    [GeneratedRegex(@"(?<![_A-Za-z0-9])__(?![\s_])[^\n]*?(?<![\s_])__(?![_A-Za-z0-9])")]
    private static partial Regex UnderscoreBold { get; }
    [GeneratedRegex(@"(?<!\*)\*(?![\s*])[^*\n]*?(?<![\s*])\*(?!\*)")]
    private static partial Regex StarItalic { get; }
    [GeneratedRegex(@"(?<![_A-Za-z0-9])_(?![\s_])[^_\n]*?(?<![\s_])_(?![_A-Za-z0-9])")]
    private static partial Regex UnderscoreItalic { get; }
    [GeneratedRegex(@"::(?!\s)[^\n]*?(?<!\s)::")]
    private static partial Regex HighlightSpan { get; }
    [GeneratedRegex(@"~~(?!\s)[^\n]*?(?<!\s)~~")]
    private static partial Regex StrikeSpan { get; }

    private static readonly InlineRule[] InlineRules =
    [
        new(CodeSpan, new MarkdownKind.Code(), 1),
        new(LinkSpan, match => new MarkdownKind.Link(match.Groups[2].Value), 1, match => match.Groups[2].Length + 3),
        new(StarBoldItalic, new MarkdownKind.BoldItalic(), 3),
        new(StarBold, new MarkdownKind.Bold(), 2),
        new(UnderscoreBold, new MarkdownKind.Bold(), 2),
        new(StarItalic, new MarkdownKind.Italic(), 1),
        new(UnderscoreItalic, new MarkdownKind.Italic(), 1),
        new(HighlightSpan, new MarkdownKind.Highlight(), 2),
        new(StrikeSpan, new MarkdownKind.Strike(), 2),
    ];

    private static IEnumerable<MarkdownRun> Inline(string line, int from)
    {
        // 只看正文：行首的语法字符不参与匹配，也不算「前面的字」。
        var body = line[from..];
        var taken = new bool[body.Length];
        List<(TextRange Range, MarkdownKind Kind, TextRange Open, TextRange Close)> found = [];
        foreach (var rule in InlineRules)
        {
            foreach (Match match in rule.Pattern.Matches(body))
            {
                TextRange range = new(match.Index, match.Length);
                if (taken.AsSpan(range.Location, range.Length).Contains(true)) continue;
                // 代码、链接里面不再认别的样式；粗体、高亮可以套着斜体等，只占住两头的标记。
                var kind = rule.Kind(match);
                var close = rule.Close(match);
                TextRange head = new(range.Location, rule.Open), tail = new(range.End - close, close);
                foreach (var used in kind is MarkdownKind.Code or MarkdownKind.Link ? [range] : new[] { head, tail })
                    taken.AsSpan(used.Location, used.Length).Fill(true);
                found.Add((range, kind, head, tail));
            }
        }
        TextRange Shift(TextRange range) => range with { Location = range.Location + from };
        // 按位置排，语法字符跟在各自的样式后面。
        return found.OrderBy(f => f.Range.Location)
            .SelectMany(f => new[] { new MarkdownRun(f.Kind, Shift(f.Range)), Syntax(Shift(f.Open)), Syntax(Shift(f.Close)) });
    }
}
