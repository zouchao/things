using Errand.App.Commands;
using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.Tests;

/// RepeatPicker（Things 的 Repeat 对话框，I4）：先选「完成后」还是每天/每周/每月/每年；
/// 每周、每月、每年下面是一列日期规则，＋ 加一条、– 去掉一条；结束：永不 / 于某天 / 重复 N 次后；
/// 「添加截止日期」+「提前 N 天」和说明行；提醒时刻；顶部的实时描述。规则文本每条日期规则一行，预览由核心算，这里只排版。
/// 译自 apps/macos/Tests/ErrandListTests/RepeatPickerModelTests.swift。
[Collection(InterfaceLanguage.Name)]
public class RepeatPickerModelTests
{
    /// 2026-12-18 是周五。
    private static readonly LocalDay D = new(2026, 12, 18);

    public RepeatPickerModelTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly RepeatDayKind Workday = new RepeatDayKind.Workday(), WeekendDay = new RepeatDayKind.WeekendDay(), AnyDay = new RepeatDayKind.Day();
    private static RepeatDayRule On(RepeatWeekday day) => new RepeatDayRule.Weekday(day);
    private static RepeatDayRule MonthDay(int day) => new RepeatDayRule.MonthDay(day);
    private static RepeatDayRule Nth(int n, RepeatDayKind kind) => new RepeatDayRule.Nth(n, kind);
    private static RepeatDayRule Nth(int n, RepeatWeekday day) => Nth(n, new RepeatDayKind.Weekday(day));
    private static RepeatDayRule Year(int month, RepeatDayRule rule) => new RepeatDayRule.YearDay(month, rule);
    private static RepeatEnd Until(int year, int month, int day) => new RepeatEnd.Until(new(year, month, day));
    private static RepeatEnd Count(int times) => new RepeatEnd.Count(times);

    private static RepeatPickerModel Editing(RepeatMode mode, string rule, LocalDay? until = null, int? count = null, LocalDay? anchor = null) =>
        new(D, new RepeatSetting(mode, rule, anchor), until, count);

    // 第一项选择

    [Fact]
    public void TheFirstChoiceIsAfterCompletionOrDailyWeeklyMonthlyYearly()
    {
        RepeatPickerModel m = new(D);
        Assert.Equal([RepeatKind.AfterCompletion, RepeatKind.Daily, RepeatKind.Weekly, RepeatKind.Monthly, RepeatKind.Yearly], Enum.GetValues<RepeatKind>());
        Assert.Equal(["完成后", "每天", "每周", "每月", "每年"], Enum.GetValues<RepeatKind>().Select(k => k.Title));
        // 新的重复从今天的星期几每周开始，和 Things 一样。
        Assert.Equal(RepeatKind.Weekly, m.Kind);
        Assert.Equal([On(RepeatWeekday.Friday)], m.DayRules);
        Assert.Equal(new RepeatSetting(RepeatMode.Schedule, "FREQ=WEEKLY;BYDAY=FR"), m.Setting);

        m.Kind = RepeatKind.AfterCompletion;
        Assert.Equal(new RepeatSetting(RepeatMode.AfterCompletion, "FREQ=WEEKLY"), m.Setting); // 每 N 个单位，没有日期规则
        m.AfterUnit = RepeatUnit.Day;
        m.Interval = 3;
        Assert.Equal("FREQ=DAILY;INTERVAL=3", m.Setting.Rule);
        Assert.Equal((false, false, false), (m.ShowsDayRules, m.ShowsEnd, m.ShowsDeadline));

        m.Kind = RepeatKind.Daily;
        m.Interval = 2;
        Assert.Equal(new RepeatSetting(RepeatMode.Schedule, "FREQ=DAILY;INTERVAL=2"), m.Setting);
        Assert.Equal((false, true, true), (m.ShowsDayRules, m.ShowsEnd, m.ShowsDeadline));
    }

    // 日期规则列表

    [Fact]
    public void WeeklyDayRulesAddWithPlusAndRemoveWithMinus()
    {
        RepeatPickerModel m = new(D) { DayRules = [On(RepeatWeekday.Monday)] };
        // ＋：加下一天（周一之后是周二）……加到周五就是工作日。
        for (var i = 0; i < 4; i++) m.AddDayRule(m.DayRules.Count - 1);
        Assert.Equal(
            [On(RepeatWeekday.Monday), On(RepeatWeekday.Tuesday), On(RepeatWeekday.Wednesday), On(RepeatWeekday.Thursday), On(RepeatWeekday.Friday)],
            m.DayRules);
        Assert.Equal("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", m.Setting.Rule);
        // –：去掉一条；最后一条不能去掉（Things 的 – 只在多于一条时可用）。
        m.RemoveDayRule(2);
        Assert.Equal("FREQ=WEEKLY;BYDAY=MO,TU,TH,FR", m.Setting.Rule);
        Assert.True(m.CanRemoveDayRule);
        m.DayRules = [On(RepeatWeekday.Monday)];
        Assert.False(m.CanRemoveDayRule);
        m.RemoveDayRule(0);
        Assert.Equal([On(RepeatWeekday.Monday)], m.DayRules);
        m.Interval = 2;
        Assert.Equal("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO", m.Setting.Rule);
    }

    [Fact]
    public void MonthlyDayRulesCoverDayNumbersNthWeekdaysLastWeekdayAndUnion()
    {
        RepeatPickerModel m = new(D) { Kind = RepeatKind.Monthly };
        Assert.Equal([MonthDay(18)], m.DayRules);
        string Rule(params ValueList<RepeatDayRule> rules)
        {
            m.DayRules = rules;
            return m.Setting.Rule;
        }
        Assert.Equal("FREQ=MONTHLY;BYMONTHDAY=18", m.Setting.Rule);
        Assert.Equal("FREQ=MONTHLY;BYDAY=3TU", Rule([Nth(3, RepeatWeekday.Tuesday)]));
        Assert.Equal("FREQ=MONTHLY;BYDAY=-1FR", Rule([Nth(-1, RepeatWeekday.Friday)]));
        Assert.Equal("FREQ=MONTHLY;BYMONTHDAY=-1", Rule([MonthDay(-1)]));
        Assert.Equal("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1", Rule([Nth(-1, Workday)]));
        Assert.Equal("FREQ=MONTHLY;BYDAY=SA,SU;BYSETPOS=1", Rule([Nth(1, WeekendDay)]));
        Assert.Equal("FREQ=MONTHLY;BYMONTHDAY=2", Rule([Nth(2, AnyDay)])); // 第 2 个「天」就是 2 号
        Assert.Equal("FREQ=MONTHLY;BYMONTHDAY=-1", Rule([Nth(-1, AnyDay)]));
        // 几条：每条一行，核心取并集；数字日合在一行。
        Assert.Equal("FREQ=MONTHLY;BYDAY=3TU\nFREQ=MONTHLY;BYMONTHDAY=1,15\nFREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
            Rule([Nth(3, RepeatWeekday.Tuesday), MonthDay(1), MonthDay(15), Nth(-1, Workday)]));
        // ＋ 在当前行后面加一条同类的下一个。
        m.DayRules = [Nth(3, RepeatWeekday.Tuesday)];
        m.AddDayRule(0);
        Assert.Equal([Nth(3, RepeatWeekday.Tuesday), Nth(4, RepeatWeekday.Tuesday)], m.DayRules);
        m.DayRules = [MonthDay(15)];
        m.AddDayRule(0);
        Assert.Equal([MonthDay(15), MonthDay(16)], m.DayRules);
    }

    [Fact]
    public void YearlyDayRulesNameTheMonth()
    {
        RepeatPickerModel m = new(D) { Kind = RepeatKind.Yearly };
        Assert.Equal([Year(12, MonthDay(18))], m.DayRules);
        string Rule(ValueList<RepeatDayRule> rules)
        {
            m.DayRules = rules;
            return m.Setting.Rule;
        }
        Assert.Equal("FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=15", Rule([Year(3, MonthDay(15))]));
        Assert.Equal("FREQ=YEARLY;BYMONTH=11;BYDAY=4TH", Rule([Year(11, Nth(4, RepeatWeekday.Thursday))]));
        Assert.Equal("FREQ=YEARLY;BYMONTH=3;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1", Rule([Year(3, Nth(-1, Workday))]));
        Assert.Equal("FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=15\nFREQ=YEARLY;BYMONTH=9;BYMONTHDAY=1", Rule([Year(3, MonthDay(15)), Year(9, MonthDay(1))]));
        m.AddDayRule(1);
        Assert.Equal(Year(10, MonthDay(1)), m.DayRules[^1]);
    }

    /// 切换种类时日期规则换成新种类的默认值（不把「周一」带进每月）。
    [Fact]
    public void ChangingTheKindResetsTheDayRulesToThatKindsDefault()
    {
        RepeatPickerModel m = new(D) { DayRules = [On(RepeatWeekday.Monday), On(RepeatWeekday.Tuesday)] };
        m.Kind = RepeatKind.Weekly; // 没变就不动
        Assert.Equal(2, m.DayRules.Count);
        m.Kind = RepeatKind.Monthly;
        Assert.Equal([MonthDay(18)], m.DayRules);
        m.Kind = RepeatKind.Weekly;
        Assert.Equal([On(RepeatWeekday.Friday)], m.DayRules);
    }

    // 结束、截止日、提醒

    [Fact]
    public void EndDateFirstThenCountAndDeadlineWithLeadDays()
    {
        Assert.Equal([RepeatEndChoice.Never, RepeatEndChoice.OnDate, RepeatEndChoice.AfterCount], Enum.GetValues<RepeatEndChoice>());
        RepeatPickerModel m = new(D) { Kind = RepeatKind.Daily, End = Until(2027, 1, 1) };
        Assert.Equal("FREQ=DAILY;UNTIL=20270101", m.Setting.Rule);
        m.End = Count(3);
        Assert.Equal("FREQ=DAILY;COUNT=3", m.Setting.Rule);
        // 多条日期规则：结束条件写在每一行（核心要求一致）。
        m.Kind = RepeatKind.Monthly;
        m.DayRules = [MonthDay(1), Nth(3, RepeatWeekday.Tuesday)];
        m.End = Until(2027, 6, 1);
        Assert.Equal("FREQ=MONTHLY;BYMONTHDAY=1;UNTIL=20270601\nFREQ=MONTHLY;BYDAY=3TU;UNTIL=20270601", m.Setting.Rule);

        Assert.Null(m.Setting.LeadDays);
        m.AddsDeadline = true;
        Assert.Equal(0, m.Setting.LeadDays);
        m.LeadDays = 5;
        Assert.Equal(5, m.Setting.LeadDays);
        m.ReminderTime = "09:30";
        Assert.Equal("09:30", m.Setting.ReminderTime);
        m.Kind = RepeatKind.AfterCompletion;
        // 截止日、结束只用于固定日程；提醒两种都有。
        Assert.Equal(new RepeatSetting(RepeatMode.AfterCompletion, "FREQ=WEEKLY", ReminderTime: "09:30"), m.Setting);
    }

    /// 说明行（Things 的例子：每月 15 日，提前 5 天 → 10 日出现、15 日截止）。
    [Fact]
    public void TheDeadlineExplanationLine()
    {
        RepeatPickerModel m = new(D) { Kind = RepeatKind.Monthly, DayRules = [MonthDay(15)] };
        Assert.Null(m.DeadlineExplanation);
        m.AddsDeadline = true;
        m.LeadDays = 5;
        Assert.Equal("每月 15 日截止，10 日出现", m.DeadlineExplanation);
        L10n.Current = new Localizer(["en"]);
        Assert.Equal("Due on the 15th, appears on the 10th", m.DeadlineExplanation);
        L10n.Current = new Localizer(["zh-Hans"]);
        m.LeadDays = 0;
        Assert.Equal("截止日就是出现的那天", m.DeadlineExplanation);
        m.DayRules = [Nth(3, RepeatWeekday.Tuesday)];
        m.LeadDays = 2;
        Assert.Equal("在重复日截止，提前 2 天出现", m.DeadlineExplanation);
    }

    /// 英文的序数后缀：11、12、13 是 th。
    [Fact]
    public void EnglishOrdinalSuffixes()
    {
        L10n.Current = new Localizer(["en"]);
        Assert.Equal(["1st", "2nd", "3rd", "4th", "11th", "12th", "13th", "20th", "21st", "22nd", "23rd", "30th", "31st"],
            new[] { 1, 2, 3, 4, 11, 12, 13, 20, 21, 22, 23, 30, 31 }.Select(RepeatPickerModel.OrdinalDay));
    }

    // 已有规则

    [Fact]
    public void RoundTripsExistingRules()
    {
        RepeatPickerModel m = new(D, new(RepeatMode.Schedule, "FREQ=MONTHLY;INTERVAL=3;BYDAY=-1FR", LeadDays: 2, ReminderTime: "08:00"), new(2027, 6, 1), null);
        Assert.Equal((RepeatKind.Monthly, 3, true, 2, "08:00"), (m.Kind, m.Interval, m.AddsDeadline, m.LeadDays, m.ReminderTime));
        Assert.Equal([Nth(-1, RepeatWeekday.Friday)], m.DayRules);
        Assert.Equal(Until(2027, 6, 1), m.End);
        Assert.Equal("FREQ=MONTHLY;INTERVAL=3;BYDAY=-1FR;UNTIL=20270601", m.Setting.Rule);

        foreach (var rule in new[]
        {
            "FREQ=MONTHLY;BYDAY=3TU\nFREQ=MONTHLY;BYMONTHDAY=1,15\nFREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
            "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR",
            "FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=15\nFREQ=YEARLY;BYMONTH=11;BYDAY=4TH",
            "FREQ=DAILY;INTERVAL=2",
            "FREQ=DAILY;UNTIL=20270601",
            "FREQ=DAILY;COUNT=7",
            "FREQ=MONTHLY;BYDAY=SA,SU;BYSETPOS=2",
        })
            Assert.Equal(rule, Editing(RepeatMode.Schedule, rule).Setting.Rule);

        var after = Editing(RepeatMode.AfterCompletion, "FREQ=MONTHLY;INTERVAL=2");
        Assert.Equal((RepeatKind.AfterCompletion, RepeatUnit.Month, 2), (after.Kind, after.AfterUnit, after.Interval));
        // 次数：核心存剩余次数，编辑时照旧显示。
        Assert.Equal(Count(4), Editing(RepeatMode.Schedule, "FREQ=DAILY", count: 4).End);
        // 一周的规则没有 BYDAY：锚点的星期几（编辑时显示成一条）。
        Assert.Equal([On(RepeatWeekday.Monday)], Editing(RepeatMode.Schedule, "FREQ=WEEKLY", anchor: new(2026, 12, 21)).DayRules);
    }

    // 顶部描述与预览

    [Fact]
    public void TheLiveSummaryReadsLikeThings()
    {
        RepeatPickerModel m = new(D);
        string Summary(RepeatKind kind, int interval, params ValueList<RepeatDayRule> rules)
        {
            m.Kind = kind;
            m.Interval = interval;
            if (rules.Count > 0) m.DayRules = rules;
            return m.Summary;
        }
        Assert.Equal("每周一、周三", Summary(RepeatKind.Weekly, 1, [On(RepeatWeekday.Monday), On(RepeatWeekday.Wednesday)]));
        Assert.Equal("每个工作日", Summary(RepeatKind.Weekly, 1, Enum.GetValues<RepeatWeekday>()[..5].Select(On).ToValueList()));
        Assert.Equal("每 2 周的周一", Summary(RepeatKind.Weekly, 2, [On(RepeatWeekday.Monday)]));
        Assert.Equal("每月第三个周二", Summary(RepeatKind.Monthly, 1, [Nth(3, RepeatWeekday.Tuesday)]));
        Assert.Equal("每月 1 日、15 日", Summary(RepeatKind.Monthly, 1, [MonthDay(1), MonthDay(15)]));
        Assert.Equal("每月最后一天", Summary(RepeatKind.Monthly, 1, [MonthDay(-1)]));
        Assert.Equal("每月最后一个工作日", Summary(RepeatKind.Monthly, 1, [Nth(-1, Workday)]));
        Assert.Equal("每 3 个月的第一个周末日", Summary(RepeatKind.Monthly, 3, [Nth(1, WeekendDay)]));
        Assert.Equal("每年 3月15日", Summary(RepeatKind.Yearly, 1, [Year(3, MonthDay(15))]));
        Assert.Equal("每年 11月第四个周四", Summary(RepeatKind.Yearly, 1, [Year(11, Nth(4, RepeatWeekday.Thursday))]));
        Assert.Equal("每天", Summary(RepeatKind.Daily, 1));
        Assert.Equal("完成后 1 周", Summary(RepeatKind.AfterCompletion, 1));
        m.End = Until(2027, 1, 31);
        Assert.Equal("完成后 1 周", m.Summary); // 完成后模式没有结束
        Assert.Equal("每天，到 2027年1月31日为止", Summary(RepeatKind.Daily, 1));
        m.End = Count(5);
        Assert.Equal("每天，共 5 次", m.Summary);

        L10n.Current = new Localizer(["en"]);
        m.End = new RepeatEnd.Never();
        Assert.Equal("Every month on the third Tuesday", Summary(RepeatKind.Monthly, 1, [Nth(3, RepeatWeekday.Tuesday)]));
        Assert.Equal("Every week on Monday, Wednesday", Summary(RepeatKind.Weekly, 1, [On(RepeatWeekday.Monday), On(RepeatWeekday.Wednesday)]));
        Assert.Equal("Every year on March 15", Summary(RepeatKind.Yearly, 1, [Year(3, MonthDay(15))]));
        m.AfterUnit = RepeatUnit.Day;
        Assert.Equal("3 days after completion", Summary(RepeatKind.AfterCompletion, 3));
    }

    [Fact]
    public void PreviewText()
    {
        static RepeatPreviewItem Item(LocalDay day) => new(day, day, null);
        RepeatPickerModel m = new(D);
        Assert.Equal("接下来：12月21日、12月23日", m.PreviewText([Item(new(2026, 12, 21)), Item(new(2026, 12, 23))]));
        m.AddsDeadline = true;
        m.LeadDays = 5;
        Assert.Equal("接下来：1月10日（1月15日截止）", m.PreviewText([new(new(2027, 1, 15), new(2027, 1, 10), new(2027, 1, 15))]));
        m.Kind = RepeatKind.AfterCompletion;
        Assert.Equal("今天完成 → 下次出现在 12月25日", m.PreviewText([Item(new(2026, 12, 25))]));
        Assert.Equal("没有接下来的日期", m.PreviewText([]));
    }

    /// 每个日期规则行的控件选项：给界面用的标题和取值（序号、星期几、月份、几号）。
    [Fact]
    public void DayRuleRowChoices()
    {
        Assert.Equal([1, 2, 3, 4, 5, -1], RepeatPickerModel.OrdinalChoices);
        Assert.Equal("第三个", RepeatPickerModel.OrdinalTitle(3));
        Assert.Equal("最后一个", RepeatPickerModel.OrdinalTitle(-1));
        Assert.Equal(["天", "工作日", "周末日", "周一", "周二", "周三", "周四", "周五", "周六", "周日"], RepeatDayKind.AllCases.Select(k => k.Title));
        Assert.Equal("15 日", RepeatPickerModel.MonthDayTitle(15));
        Assert.Equal("最后一天", RepeatPickerModel.MonthDayTitle(-1));
        Assert.Equal("3月", RepeatPickerModel.MonthTitle(3));
    }

    /// 行上的重复标记：计划里的期次、副本、模板各一种，普通行没有。
    [Fact]
    public void RowBadgesForForecastCopyAndTemplate()
    {
        LocalDay day = new(2026, 12, 21);
        static RepeatStyle? Style(ViewID view, RepeatBadge? badge) => TaskListRow.From(new TaskRow("t", "例会") { RepeatBadge = badge }, view, D).RepeatStyle;
        Assert.Equal(RepeatStyle.Forecast, Style(V.Upcoming, new RepeatBadge.Forecast("t", day)));
        Assert.Equal(RepeatStyle.Copy, Style(V.Today, new RepeatBadge.Copy("t", day)));
        Assert.Equal(RepeatStyle.Template, Style(V.Project("p"), new RepeatBadge.Template("r")));
        Assert.Null(Style(V.Today, null));
    }
}
