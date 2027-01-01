using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.Tests;

/// J2（T30）：备注边写边渲染 Markdown（Things 的 Markdown Guide）。每种语法认出来的范围（UTF-16）。
/// 译自 apps/macos/Tests/ErrandListTests/MarkdownStylerTests.swift 的识别部分；排出来的属性归外壳。
public class MarkdownStylerTests
{
    private static readonly MarkdownKind Bold = new MarkdownKind.Bold(), Italic = new MarkdownKind.Italic(), Syntax = new MarkdownKind.Syntax();

    private static string Slice(string text, TextRange range) => text.Substring(range.Location, range.Length);

    /// 某种样式认出来的原文片段（按出现顺序）。
    private static IEnumerable<string> Texts(string text, MarkdownKind kind) =>
        MarkdownStyler.Runs(text).Where(r => r.Kind == kind).Select(r => Slice(text, r.Range));

    private static IEnumerable<string> Headings(string text, int level) => Texts(text, new MarkdownKind.Heading(level));

    [Fact]
    public void HeadingsOneToSixNeedTheSpaceAndKeepTheirHashes()
    {
        const string text = "# 一\n## 二\n### 三\n###### 六\n####### 七\n#没有空格";
        Assert.Equal(["# 一"], Headings(text, 1));
        Assert.Equal(["## 二"], Headings(text, 2));
        Assert.Equal(["### 三"], Headings(text, 3));
        Assert.Equal(["###### 六"], Headings(text, 6));
        Assert.Equal(["# ", "## ", "### ", "###### "], Texts(text, Syntax));
        Assert.Empty(Headings(text, 7));
    }

    [Fact]
    public void InlineEmphasisWithBothMarkers()
    {
        const string text = "要 **粗** 和 __也粗__，*斜* 和 _也斜_，::高亮:: 与 ~~删掉~~";
        Assert.Equal(["**粗**", "__也粗__"], Texts(text, Bold));
        Assert.Equal(["*斜*", "_也斜_"], Texts(text, Italic));
        Assert.Equal(["::高亮::"], Texts(text, new MarkdownKind.Highlight()));
        Assert.Equal(["~~删掉~~"], Texts(text, new MarkdownKind.Strike()));
        Assert.Equal(["**", "**", "__", "__", "*", "*", "_", "_", "::", "::", "~~", "~~"], Texts(text, Syntax));
        Assert.Equal(["***都有***"], Texts("***都有***", new MarkdownKind.BoldItalic()));
        Assert.Empty(Texts("***都有***", Bold));
    }

    /// 表情是两个 UTF-16 单元。
    [Fact]
    public void RangesAreUTF16() => Assert.Equal(new TextRange(3, 6), MarkdownStyler.Runs("😀 **加粗** 👍").First(r => r.Kind == Bold).Range);

    [Fact]
    public void SnakeCaseAndLoneStarsAreNotEmphasis()
    {
        Assert.Empty(Texts("file_name_here 和 2 * 3 * 4", Italic));
        Assert.Empty(Texts("**没关上", Bold));
    }

    [Fact]
    public void EmphasisNextToChineseCharacters()
    {
        Assert.Equal(["**别忘了**"], Texts("出发，**别忘了**护照", Bold));
        Assert.Equal(["_带伞_"], Texts("记得_带伞_哦", Italic));
    }

    [Fact]
    public void QuoteListsAndTasks()
    {
        const string text = "> 引用\n- 一\n* 二\n+ 三\n• 四\n  1. 编号\n- [ ] 待办\n- [x] 做完\n- [~] 取消";
        Assert.Equal(["> 引用"], Texts(text, new MarkdownKind.Quote()));
        Assert.Equal(["- ", "* ", "+ ", "• ", "1. ", "- [ ] ", "- [x] ", "- [~] "], Texts(text, new MarkdownKind.ListMarker()));
        Assert.Equal(["做完"], Texts(text, new MarkdownKind.TaskDone()));
        Assert.Equal(["取消"], Texts(text, new MarkdownKind.TaskCanceled()));
    }

    [Fact]
    public void InlineCodeAndFencesProtectTheirContent()
    {
        const string text = "用 `**不粗**` 吧\n```swift\nlet a = **b**\n```\n**粗**";
        Assert.Equal(["`**不粗**`"], Texts(text, new MarkdownKind.Code()));
        Assert.Equal(["```swift", "let a = **b**", "```"], Texts(text, new MarkdownKind.CodeBlock()));
        Assert.Equal(["**粗**"], Texts(text, Bold)); // 代码里不认别的样式
        bool InCode(string part) => MarkdownStyler.IsInCode(text, text.IndexOf(part, StringComparison.Ordinal));
        Assert.True(InCode("let"));
        Assert.True(InCode("不粗"));
        Assert.False(InCode("吧"));
    }

    [Fact]
    public void AnUnclosedFenceRunsToTheEnd() => Assert.Equal(["```", "还没关", "**x**"], Texts("```\n还没关\n**x**", new MarkdownKind.CodeBlock()));

    [Fact]
    public void LinksAndRules()
    {
        const string text = "看 [地图](https://maps.example/rome) 吧\n---\n***\n- - 不是";
        var link = MarkdownStyler.Runs(text).First(r => r.Kind is MarkdownKind.Link);
        Assert.Equal(new MarkdownKind.Link("https://maps.example/rome"), link.Kind);
        Assert.Equal("[地图](https://maps.example/rome)", Slice(text, link.Range));
        Assert.Equal(["---", "***"], Texts(text, new MarkdownKind.Rule()));
    }

    /// 编辑器按整块画底色（K1）：从开头的 ``` 到结尾的 ```，没关上的到全文末尾。Mac 上在画底色的测试里。
    [Fact]
    public void ACodeBlockIsOneRange()
    {
        const string text = "前\n```\na\n```\n中\n  ```js\nb\n";
        Assert.Equal(["```\na\n```", "  ```js\nb\n"], MarkdownStyler.CodeBlocks(text).Select(range => Slice(text, range)));
        Assert.Empty(MarkdownStyler.CodeBlocks("没有"));
    }
}

/// N74：标题里的换行符不让一行变成两行。
/// 译自 apps/macos/Tests/ErrandListTests/LongTitleTests.swift 的 testALineBreakInTheTitleDoesNotAddALine（不量高度，只查文字）。
public class SingleLineTextTests
{
    [Theory]
    [InlineData("\n")]
    [InlineData("\r")]
    [InlineData("\r\n")]
    [InlineData("\v")]
    [InlineData("\f")]
    [InlineData("\u0085")]
    [InlineData("\u2028")]
    [InlineData("\u2029")]
    public void ALineBreakInTheTitleDoesNotAddALine(string separator) =>
        Assert.Equal($"第一行{new string(' ', separator.Length)}第二行", $"第一行{separator}第二行".SingleLine());

    [Fact]
    public void OtherTextIsUntouched() => Assert.Equal("a\tb 👍\u00a0c", "a\tb 👍\u00a0c".SingleLine());
}
