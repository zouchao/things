using Errand.App.Commands;

namespace Errand.App.Tests;

/// 名字匹配的折叠。Mac 靠 Foundation 的字符串变换，.NET 没有对应的接口，所以逐字符和 Swift 的真实输出比对。
public class TextMatchTests
{
    /// 译自 ExternalPagesWiringTests.testTheFilterFoldsExactlyLikeQuickFind（样本相同，期望值来自 Swift）。
    [Theory]
    [InlineData("ＪＩＲＡ", "jira")]
    [InlineData("StandUp", "standup")]
    [InlineData("ÉCOLE", "ecole")]
    [InlineData("日历", "日历")]
    [InlineData("  Teams  ", "  teams  ")]
    [InlineData("ｶﾚﾝﾀﾞｰ", "カレンタﾞー")]
    [InlineData("", "")]
    public void FoldsWidthCaseAndDiacritics(string text, string folded) => Assert.Equal(folded, TextMatch.Fold(text));

    [Theory]
    [InlineData("Weekly STANDUP", "ｓｔａｎｄｕｐ")]
    [InlineData("修登录超时", "登录")]
    [InlineData("ÉCOLE", "ecole")]
    public void MatchesFoldedNeedles(string title, string query) => Assert.True(TextMatch.Matches(title, TextMatch.Fold(query)));

    /// Unicode 16 新增的大小写对：Windows 自带的 ICU 不认识，靠 TextMatch 自己的表。BMP 外的两段不在下面的逐字符比对里。
    [Theory]
    [InlineData(0xA7DC, 0x019B)]
    [InlineData(0x10D50, 0x10D70)]
    [InlineData(0x10D65, 0x10D85)]
    [InlineData(0x16EA0, 0x16EBB)]
    [InlineData(0x16EB8, 0x16ED3)]
    public void FoldsUnicode16CasePairs(int upper, int lower) =>
        Assert.Equal(char.ConvertFromUtf32(lower), TextMatch.Fold(char.ConvertFromUtf32(upper)));

    /// BMP 全部字符：折叠有变化的那些与 Swift 一致，其余原样返回。
    [Fact]
    public void FoldsEveryBmpCharacterLikeFoundation()
    {
        var expected = MacFixtures.Table("mac-fold.tsv").ToDictionary(r => r[0], r => r[1]);
        var wrong = new List<string>();
        for (var value = 0x20; value <= 0xFFFD; value++)
        {
            if (value is >= 0xD800 and <= 0xDFFF) continue;
            var hex = value.ToString("x");
            var actual = MacFixtures.ToHex(TextMatch.Fold(((char)value).ToString()));
            if (actual != expected.GetValueOrDefault(hex, hex)) wrong.Add($"{hex}: {actual}, Swift {expected.GetValueOrDefault(hex, hex)}");
        }
        Assert.Empty(wrong);
    }

    /// 组合记号、假名浊点、字素边界（「ガ」不算包含「カ」）、空查询：与 Swift 一致。
    [Fact]
    public void FoldsAndMatchesWholeStringsLikeSwift()
    {
        foreach (var row in MacFixtures.Table("mac-match.tsv"))
        {
            var (title, query) = (MacFixtures.FromHex(row[0]), MacFixtures.FromHex(row[1]));
            Assert.Equal((title, row[2]), (title, MacFixtures.ToHex(TextMatch.Fold(title))));
            Assert.Equal((query, row[3]), (query, MacFixtures.ToHex(TextMatch.Fold(query))));
            Assert.Equal((title, query, row[4] == "yes"), (title, query, TextMatch.Matches(title, TextMatch.Fold(query))));
        }
    }
}
