using Errand.App.Commands;
using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.Tests;

/// J2（T30）：备注里的列表和 Markdown 快捷键（Things 的「Writing Notes」「Markdown Guide」）。纯函数：
/// 输入全文和选区，返回一次替换（范围、新文字、之后的选区），编辑器照着改，撤销是一步。
/// 译自 apps/macos/Tests/ErrandListTests/MarkdownEditingTests.swift。
public class MarkdownEditingTests
{
    /// 应用一次编辑，返回新文字和光标（`|` 标光标，`[…]` 标选区）。
    private static string? Run(string marked, Func<string, TextRange, MarkdownEdit?> edit)
    {
        var (text, selection) = Parse(marked);
        return edit(text, selection) is { } e
            ? Render(text.Remove(e.Range.Location, e.Range.Length).Insert(e.Range.Location, e.Replacement), e.Selection) : null;
    }

    private static (string Text, TextRange Selection) Parse(string marked)
    {
        if (marked.IndexOf('|') is >= 0 and var caret) return (marked.Remove(caret, 1), new(caret, 0));
        int start = marked.IndexOf('['), end = marked.LastIndexOf(']');
        return (marked.Remove(end, 1).Remove(start, 1), new(start, end - start - 1));
    }

    private static string Render(string text, TextRange selection) => selection.Length == 0
        ? text.Insert(selection.Location, "|") : text.Insert(selection.End, "]").Insert(selection.Location, "[");

    private static string? Newline(string marked) => Run(marked, MarkdownEditing.Newline);
    private static string? Space(string marked) => Run(marked, MarkdownEditing.Space);
    private static string? Apply(MarkdownAction action, string marked) => Run(marked, (text, selection) => MarkdownEditing.Apply(action, text, selection));

    // 列表

    [Theory]
    [InlineData("- 牛奶|", "- 牛奶\n- |")]
    [InlineData("* 牛奶|", "* 牛奶\n* |")]
    [InlineData("+ 牛奶|", "+ 牛奶\n+ |")]
    [InlineData("• 牛奶|", "• 牛奶\n• |")]
    [InlineData("  - 鸡蛋|", "  - 鸡蛋\n  - |")]
    [InlineData("> 引用|", "> 引用\n> |")]
    public void ReturnContinuesBulletsWithTheSameMarkerAndIndent(string before, string after) => Assert.Equal(after, Newline(before));

    [Theory]
    [InlineData("1. 一|", "1. 一\n2. |")]
    [InlineData("9) 九|", "9) 九\n10) |")]
    [InlineData("- [x] 做完|", "- [x] 做完\n- [ ] |")]
    [InlineData("- [ ] 订票|", "- [ ] 订票\n- [ ] |")]
    public void ReturnNumbersTheNextItemAndUnchecksTheNextTask(string before, string after) => Assert.Equal(after, Newline(before));

    [Fact]
    public void ReturnInTheMiddleSplitsTheItem() => Assert.Equal("- 牛\n- |奶", Newline("- 牛|奶"));

    [Theory]
    [InlineData("- 牛奶\n- |", "- 牛奶\n|")]
    [InlineData("- 牛奶\n  - |", "- 牛奶\n- |")] // 有缩进的先退一档
    [InlineData("1. 一\n2. |", "1. 一\n|")]
    [InlineData("- [ ] |", "|")]
    [InlineData("> |", "|")]
    public void ReturnOnAnEmptyItemEndsTheList(string before, string after) => Assert.Equal(after, Newline(before));

    [Theory]
    [InlineData("普通|")]
    [InlineData("```\n- 不是列表|\n```")] // 代码块里不续列表
    [InlineData("-没有空格|")]
    [InlineData("-| 在符号里")]
    public void ReturnOnPlainTextOrInCodeIsAPlainNewline(string before) => Assert.Null(Newline(before));

    [Theory]
    [InlineData(MarkdownAction.Indent, "- 一|", "  - 一|")]
    [InlineData(MarkdownAction.Indent, "[- 一\n- 二]", "[  - 一\n  - 二]")]
    [InlineData(MarkdownAction.Outdent, "    - 一|", "  - 一|")]
    [InlineData(MarkdownAction.Outdent, " - 一|", "- 一|")]
    [InlineData(MarkdownAction.Outdent, "- 一|", null)] // 没有可退的
    public void IndentAndOutdentByTwoSpaces(MarkdownAction action, string before, string? after) => Assert.Equal(after, Apply(action, before));

    [Theory]
    [InlineData("|- 一", "  |- 一")]
    [InlineData("  |1. 一", "    |1. 一")]
    [InlineData("- |一", null)] // 符号后面是普通空格
    [InlineData("|普通", null)]
    public void SpaceInFrontOfTheBulletIndents(string before, string? after) => Assert.Equal(after, Space(before));

    // 行级样式

    [Theory]
    [InlineData(MarkdownAction.Heading1, "行|程", "# 行|程")]
    [InlineData(MarkdownAction.Heading2, "# 行程|", "## 行程|")]
    [InlineData(MarkdownAction.Heading2, "## 行程|", "行程|")] // 再按一次同级就去掉
    [InlineData(MarkdownAction.Heading6, "|x", "###### |x")]
    public void HeadingsReplaceOrToggleTheLevel(MarkdownAction action, string before, string after) => Assert.Equal(after, Apply(action, before));

    [Theory]
    [InlineData(MarkdownAction.Quote, "[一\n二]", "[> 一\n> 二]")]
    [InlineData(MarkdownAction.Quote, "[> 一\n> 二]", "[一\n二]")]
    [InlineData(MarkdownAction.BulletList, "[一\n二]", "[- 一\n- 二]")]
    [InlineData(MarkdownAction.BulletList, "[- 一\n- 二]", "[一\n二]")]
    [InlineData(MarkdownAction.NumberedList, "[一\n- 二]", "[1. 一\n2. 二]")]
    [InlineData(MarkdownAction.NumberedList, "[1. 一\n2. 二]", "[一\n二]")]
    public void QuoteAndListsConvertEverySelectedLine(MarkdownAction action, string before, string after) => Assert.Equal(after, Apply(action, before));

    /// 结果里自己带着方括号，上面的标记写法分不清，直接比文字和选区。
    [Fact]
    public void TaskListConvertsEverySelectedLine() =>
        Assert.Equal(new MarkdownEdit(new(0, 5), "- [ ] 一\n- [ ] 二", new(0, 15)), MarkdownEditing.Apply(MarkdownAction.TaskList, "一\n- 二", new(0, 5)));

    [Theory]
    [InlineData(MarkdownAction.CompleteTask, "- [ ] 订|票", "- [x] 订|票")]
    [InlineData(MarkdownAction.CompleteTask, "- [x] 订|票", "- [ ] 订|票")]
    [InlineData(MarkdownAction.CompleteTask, "- [X] 订|票", "- [ ] 订|票")]
    [InlineData(MarkdownAction.CancelTask, "- [ ] 订|票", "- [~] 订|票")]
    [InlineData(MarkdownAction.CancelTask, "- [~] 订|票", "- [ ] 订|票")]
    [InlineData(MarkdownAction.CompleteTask, "订|票", "- [x] 订|票")] // 普通的一行变成做完的任务
    public void CompleteAndCancelTasks(MarkdownAction action, string before, string after) => Assert.Equal(after, Apply(action, before));

    // 行内样式

    [Theory]
    [InlineData(MarkdownAction.Bold, "买 [牛奶] 吧", "买 **[牛奶]** 吧")]
    [InlineData(MarkdownAction.Bold, "买 **[牛奶]** 吧", "买 [牛奶] 吧")]
    [InlineData(MarkdownAction.Bold, "买 [**牛奶**] 吧", "买 [牛奶] 吧")]
    [InlineData(MarkdownAction.Italic, "[斜]", "*[斜]*")]
    [InlineData(MarkdownAction.Highlight, "[亮]", "::[亮]::")]
    [InlineData(MarkdownAction.Strike, "[划]", "~~[划]~~")]
    [InlineData(MarkdownAction.Code, "[x]", "`[x]`")]
    public void InlineStylesWrapTheSelectionAndToggleOff(MarkdownAction action, string before, string after) => Assert.Equal(after, Apply(action, before));

    [Theory]
    [InlineData(MarkdownAction.Bold, "a |b", "a **|**b")]
    [InlineData(MarkdownAction.Highlight, "|", "::|::")]
    public void InlineStylesWithNoSelectionInsertAPairAroundTheCaret(MarkdownAction action, string before, string after) => Assert.Equal(after, Apply(action, before));

    [Theory]
    [InlineData("[let a = 1]", "```\n[let a = 1]\n```")]
    [InlineData("|", "```\n|\n```")]
    public void CodeBlockFencesTheSelectedLines(string before, string after) => Assert.Equal(after, Apply(MarkdownAction.CodeBlock, before));

    [Theory]
    [InlineData("看 [地图] 吧", "看 [地图](|) 吧")]
    [InlineData("[https://a.example]", "[|](https://a.example)")]
    [InlineData("|", "[|]()")]
    public void LinkWrapsTextOrAURL(string before, string after) => Assert.Equal(after, Apply(MarkdownAction.Link, before));

    /// Mac 的键位不搬过来（Windows 的由外壳定）：这里只查动作齐全、名字对得上。
    [Fact]
    public void EveryActionHasAnIdAndAName()
    {
        var actions = Enum.GetValues<MarkdownAction>();
        Assert.Equal(21, actions.Length);
        Assert.Equal(actions, MarkdownActions.MenuGroups.SelectMany(g => g));
        Assert.All(actions, action => Assert.Equal(action, MarkdownAction.Parse(action.Id)));
        Assert.Null(MarkdownAction.Parse("heading7"));
        foreach (var language in new[] { "zh-Hans", "en" })
        {
            Localizer localizer = new([language]);
            Assert.All(actions, action => Assert.NotEqual(action.ResourceKey, localizer[action.ResourceKey]));
        }
        Assert.Equal("heading3", MarkdownAction.Heading3.Id);
    }
}
