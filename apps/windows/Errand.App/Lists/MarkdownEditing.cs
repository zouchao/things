// 备注里的列表和格式快捷键（J2、T30，Things 的「Writing Notes」「Markdown Guide」）：纯函数，输入全文和选区，
// 返回一次替换。编辑器照着改，撤销是一步，输入法、拼写检查照常。
// 移植自 apps/macos/Sources/ErrandList/MarkdownEditing.swift。
using System.Globalization;
using System.Text.RegularExpressions;
using Errand.App.Commands;
using Errand.App.Store;

namespace Errand.App.Lists;

/// <param name="Range">被替换的原文范围（UTF-16）。</param>
/// <param name="Replacement">换成什么。</param>
/// <param name="Selection">替换之后的选区（在新文字里）。</param>
public readonly record struct MarkdownEdit(TextRange Range, string Replacement, TextRange Selection);

public static partial class MarkdownEditing
{
    /// 缩进一档两个空格（Things：Increase indent (2 spaces)）。
    private const string IndentUnit = "  ";

    /// 一行开头的列表前缀：缩进、符号、任务框。`Length`：整个前缀（含后面的空格）的长度。
    private sealed record ListPrefix(string Indent, string Marker, string? Task, int Length)
    {
        public int? Number => int.TryParse(Marker[..^1], NumberStyles.None, CultureInfo.InvariantCulture, out var number) ? number : null;
    }

    private static ListPrefix? PrefixOf(string line) => MarkdownStyler.ListLine.Match(line) is { Success: true, Groups: var groups } match
        ? new(groups[1].Value, groups[2].Value, groups[4].Success ? groups[4].Value : null, match.Length) : null;

    [GeneratedRegex("^( *)> ?")]
    private static partial Regex QuotePrefix { get; }

    private static string Substring(this string text, TextRange range) => text.Substring(range.Location, range.Length);

    private static TextRange Caret(int location) => new(location, 0);

    /// 光标所在行（或选区覆盖的各行）的范围，不含换行符。
    private static List<TextRange> LineRanges(string text, TextRange selection) =>
    [
        .. MarkdownStyler.Lines(text).Where(line =>
            (selection.Location >= line.Location && selection.Location <= line.End)
            || (selection.Length > 0 && Math.Max(line.Location, selection.Location) < Math.Min(line.End, selection.End))),
    ];

    // 回车、空格

    /// 回车：在列表、任务、引用里续下一项（编号 +1、任务框清空）；空的一项结束列表（有缩进时先退一档）。
    /// null：普通换行。
    public static MarkdownEdit? Newline(string text, TextRange selection)
    {
        if (selection.Length != 0 || MarkdownStyler.IsInCode(text, selection.Location)) return null;
        var line = LineRanges(text, selection)[0];
        var content = text.Substring(line);
        string prefix;
        int used;
        if (PrefixOf(content) is { } list)
        {
            if (list.Length == content.Length)
            {
                // 空的一项：有缩进先退一档，没有就去掉符号、结束列表
                var replacement = list.Indent.Length == 0 ? "" : content[Math.Min(IndentUnit.Length, list.Indent.Length)..];
                return new(line, replacement, Caret(line.Location + replacement.Length));
            }
            var marker = list.Number is { } number ? $"{number + 1}{list.Marker[^1]}" : list.Marker;
            prefix = $"{list.Indent}{marker} {(list.Task is null ? "" : "[ ] ")}";
            used = list.Length;
        }
        else if (QuotePrefix.Match(content) is { Success: true } quote)
        {
            if (quote.Length == content.Length) return new(line, "", Caret(line.Location));
            prefix = quote.Groups[1].Value + "> ";
            used = quote.Length;
        }
        else
        {
            return null;
        }
        // 光标在符号里面（还没到正文）时按普通换行
        if (selection.Location < line.Location + used) return null;
        return new(selection, "\n" + prefix, Caret(selection.Location + 1 + prefix.Length));
    }

    /// 空格：光标在列表符号前面（只有缩进在左边）时缩进这一行（Things）；null：普通空格。
    public static MarkdownEdit? Space(string text, TextRange selection)
    {
        if (selection.Length != 0) return null;
        var line = LineRanges(text, selection)[0];
        if (PrefixOf(text.Substring(line)) is not { } list || selection.Location - line.Location > list.Indent.Length) return null;
        return new(Caret(line.Location), IndentUnit, Caret(selection.Location + IndentUnit.Length));
    }

    // 快捷键

    public static MarkdownEdit? Apply(MarkdownAction action, string text, TextRange selection) => action switch
    {
        <= MarkdownAction.Heading6 => Rewrite(text, selection, line => Heading(line, action - MarkdownAction.Heading1 + 1)),
        MarkdownAction.Quote => ToggleLines(text, selection, line => line.StartsWith("> ", StringComparison.Ordinal), line => "> " + line, line => line[2..]),
        MarkdownAction.BulletList =>
            ToggleLines(text, selection, line => PrefixOf(line) is { Number: null, Task: null }, line => "- " + StripList(line), StripList),
        MarkdownAction.NumberedList => Numbered(text, selection),
        MarkdownAction.TaskList => ToggleLines(text, selection, line => PrefixOf(line) is { Task: not null }, line => "- [ ] " + StripList(line), StripList),
        MarkdownAction.CompleteTask => Rewrite(text, selection, line => Mark(line, "x")),
        MarkdownAction.CancelTask => Rewrite(text, selection, line => Mark(line, "~")),
        MarkdownAction.Indent => Rewrite(text, selection, line => IndentUnit + line),
        MarkdownAction.Outdent => Rewrite(text, selection, line => line[Math.Min(CountLeading(line, ' '), IndentUnit.Length)..]),
        MarkdownAction.Bold => Wrap(text, selection, "**"),
        MarkdownAction.Italic => Wrap(text, selection, "*"),
        MarkdownAction.Highlight => Wrap(text, selection, "::"),
        MarkdownAction.Strike => Wrap(text, selection, "~~"),
        MarkdownAction.Code => Wrap(text, selection, "`"),
        MarkdownAction.CodeBlock => new MarkdownEdit(selection, $"```\n{text.Substring(selection)}\n```", selection with { Location = selection.Location + 4 }),
        MarkdownAction.Link => Link(text, selection),
    };

    private static int CountLeading(string line, char c) => line.TakeWhile(x => x == c).Count();

    private static string Heading(string line, int level)
    {
        var current = CountLeading(line, '#');
        var body = current > 0 && current < line.Length && line[current] == ' ' ? line[(current + 1)..] : line;
        return current == level ? body : $"{new string('#', level)} {body}";
    }

    /// 去掉列表符号和任务框，保留缩进。
    private static string StripList(string line) => PrefixOf(line) is { } list ? list.Indent + line[list.Length..] : line;

    /// 任务框改成 `state`；已经是就改回 `[ ]`；不是任务就变成这个状态的任务。
    private static string Mark(string line, string state)
    {
        if (PrefixOf(line) is not { Task: { } task } list) return $"- [{state}] {StripList(line).Trim(' ')}";
        var next = task.ToLowerInvariant() == state ? " " : state;
        return $"{list.Indent}{list.Marker} [{next}] {line[list.Length..]}";
    }

    private static MarkdownEdit? Numbered(string text, TextRange selection)
    {
        if (LineRanges(text, selection).All(line => PrefixOf(text.Substring(line)) is { Number: not null })) return Rewrite(text, selection, StripList);
        var n = 0;
        return Rewrite(text, selection, line =>
        {
            var indent = PrefixOf(line)?.Indent ?? "";
            return $"{indent}{++n}. {StripList(line)[indent.Length..]}";
        });
    }

    private static MarkdownEdit? ToggleLines(
        string text, TextRange selection, Func<string, bool> has, Func<string, string> add, Func<string, string> remove) =>
        Rewrite(text, selection, LineRanges(text, selection).All(line => has(text.Substring(line))) ? remove : add);

    /// 把选区覆盖的各行逐行改写，作为一次替换。选区跟着行首的变化平移（单光标）或盖住改写后的各行（多行选区）。
    private static MarkdownEdit? Rewrite(string text, TextRange selection, Func<string, string> change)
    {
        var ranges = LineRanges(text, selection);
        TextRange span = new(ranges[0].Location, ranges[^1].End - ranges[0].Location);
        string[] before = [.. ranges.Select(range => text.Substring(range))], after = [.. before.Select(change)];
        if (before.SequenceEqual(after)) return null;
        var replacement = string.Join("\n", after);
        return new(span, replacement, selection.Length > 0
            ? new(span.Location, replacement.Length)
            : Caret(Math.Max(span.Location, selection.Location + after[0].Length - before[0].Length)));
    }

    /// 行内样式：包住选区；已经包着就拿掉；没选字时插入一对标记，光标在中间。
    private static MarkdownEdit Wrap(string text, TextRange selection, string mark)
    {
        var inner = text.Substring(selection);
        if (selection.Length >= 2 * mark.Length && inner.StartsWith(mark, StringComparison.Ordinal) && inner.EndsWith(mark, StringComparison.Ordinal))
        {
            var bare = inner[mark.Length..^mark.Length];
            return new(selection, bare, selection with { Length = bare.Length });
        }
        if (selection.Length > 0 && text.AsSpan(0, selection.Location).EndsWith(mark) && text.AsSpan(selection.End).StartsWith(mark))
        {
            TextRange outer = new(selection.Location - mark.Length, selection.Length + 2 * mark.Length);
            return new(outer, inner, selection with { Location = outer.Location });
        }
        return new(selection, mark + inner + mark, selection with { Location = selection.Location + mark.Length });
    }

    [GeneratedRegex(@"^[a-z][a-z0-9+.-]*://\S+\z|^\S+\.[a-z]{2,}(/\S*)?\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Url { get; }

    /// 选的是网址：`[|](网址)`；选的是文字：`[文字](|)`；什么都没选：`[|]()`。
    private static MarkdownEdit Link(string text, TextRange selection)
    {
        var inner = text.Substring(selection);
        if (Url.IsMatch(inner)) return new(selection, $"[]({inner})", Caret(selection.Location + 1));
        var replacement = $"[{inner}]()";
        return new(selection, replacement, Caret(inner.Length == 0 ? selection.Location + 1 : selection.Location + replacement.Length - 1));
    }
}
