using Errand.App.Commands;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// I3：When / 截止日输入框的建议行怎么写。左边是识别出的结果，右边灰字是另一种写法；带时间时左边跟着时间，截止日丢掉的时间在右边说明。
/// 译自 apps/macos/Tests/ErrandListTests/DateSuggestionTextTests.swift。
[Collection(InterfaceLanguage.Name)]
public class DateSuggestionTextTests
{
    private static readonly LocalDay D = new(2026, 12, 18);

    public DateSuggestionTextTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static (string Title, string Detail) Text(When when, CandidateLabel label, string? time = null, bool timeIgnored = false)
    {
        var text = DateSuggestionText.From(new DateCandidate(when, time, label, "", timeIgnored), D);
        return (text.Title, text.Detail);
    }

    private static (string Title, string Detail) Text(int year, int month, int day, CandidateLabel label, string? time = null, bool timeIgnored = false) =>
        Text(On(new(year, month, day)), label, time, timeIgnored);

    private static readonly CandidateLabel Date = new CandidateLabel.Date(), Tomorrow = new CandidateLabel.Tomorrow();
    private static CandidateLabel Offset(int count, string unit) => new CandidateLabel.Offset(count, unit);

    [Fact]
    public void Chinese()
    {
        Assert.Equal(("周二 3月16日 2027", "88 天后"), Text(2027, 3, 16, Date));
        Assert.Equal(("10 周后", "2027年2月26日 周五"), Text(2027, 2, 26, Offset(10, "week")));
        Assert.Equal(("今天", "12月18日 周五"), Text(2026, 12, 18, new CandidateLabel.Today()));
        Assert.Equal("明天", Text(2026, 12, 19, Tomorrow).Title);
        Assert.Equal("今晚", Text(On(D, evening: true), new CandidateLabel.Evening()).Title);
        Assert.Equal(("某天", ""), Text(new When.Someday(), new CandidateLabel.Someday()));
        Assert.Equal(("随时", ""), Text(new When.Anytime(), new CandidateLabel.Anytime()));
        Assert.Equal("1 天后", Text(2026, 12, 19, Date).Detail);
        // 带时间：左边跟着时间（Things「Tomorrow 10:00」）。
        Assert.Equal("明天 10:00", Text(2026, 12, 19, Tomorrow, time: "10:00").Title);
        // 截止日丢掉的时间：右边说明。
        Assert.Equal("4 天后 · 截止日期不带时间", Text(2026, 12, 22, Date, timeIgnored: true).Detail);
    }

    [Fact]
    public void EnglishLikeThings()
    {
        L10n.Current = new Localizer(["en"]);
        Assert.Equal("Tue, Mar 17", Text(2026, 3, 17, Date).Title);
        Assert.Equal(("in 10 weeks", "Fri, Feb 26, 2027"), Text(2027, 2, 26, Offset(10, "week")));
        Assert.Equal("in 88 days", Text(2027, 3, 16, Date).Detail);
        Assert.Equal("Tomorrow at 10:00", Text(2026, 12, 19, Tomorrow, time: "10:00").Title);
        Assert.Equal("in 1 month", Text(2027, 1, 18, Offset(1, "month")).Title);
        Assert.Equal("in 1 week", Text(2026, 12, 25, Offset(1, "week")).Title);
        Assert.Equal("in 4 days · Deadlines have no time", Text(2026, 12, 22, Date, timeIgnored: true).Detail);
    }

    /// 年份只在不是今年时写（K2 复查）：今年的「周日 12月20日 15:00」，明年的「周二 1月5日 2027」；右边一列也一样。
    [Fact]
    public void TheYearOnlyWhenItIsNotThisYear()
    {
        Assert.Equal(("周日 12月20日 15:00", "2 天后"), Text(2026, 12, 20, Date, time: "15:00"));
        Assert.Equal("周二 1月5日 2027", Text(2027, 1, 5, Date).Title);
        Assert.Equal("12月25日 周五", Text(2026, 12, 25, Offset(1, "week")).Detail);
        Assert.Equal("2027年2月26日 周五", Text(2027, 2, 26, Offset(10, "week")).Detail);
        L10n.Current = new Localizer(["en"]);
        Assert.Equal("Sun, Dec 20 at 15:00", Text(2026, 12, 20, Date, time: "15:00").Title);
        Assert.Equal("Tue, Jan 5, 2027", Text(2027, 1, 5, Date).Title);
        Assert.Equal("Fri, Dec 25", Text(2026, 12, 25, Offset(1, "week")).Detail);
    }

    /// 卡片的截止日期行（Things「Deadline: Jan 19, 2026  70 days left」）：带年份的日期。
    [Fact]
    public void DeadlineRowTextLikeThings()
    {
        Assert.Equal("2027年1月19日", RowFormat.DeadlineDate(new(2027, 1, 19)));
        L10n.Current = new Localizer(["en"]);
        Assert.Equal("Jan 19, 2026", RowFormat.DeadlineDate(new(2026, 1, 19)));
    }
}
