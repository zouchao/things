// When / 截止日输入框的建议行怎么写（I3，照 Things）。左边是识别出的结果，右边灰字是另一种写法：
// - 日期：左「周二 3月17日 2026」（Things「Tue, Mar 17, 2026」），右「127 天后」；
// - 相对的（10w、2个月后）：左「10 周后」，右「2027年2月26日 周五」；今天、明天、今晚的右边也是日期；
// - 带时间：左边跟着时间；截止日丢掉的时间在右边说明。
// 移植自 apps/macos/Sources/ErrandList/DateSuggestionText.swift。
using System.Globalization;
using Errand.App.Commands;
using Errand.App.Store;

namespace Errand.App.Lists;

public sealed record DateSuggestionText(string Title, string Detail)
{
    public static DateSuggestionText From(DateCandidate c, LocalDay today)
    {
        // 年份只在不是今年时写（Things 的「Tue, Mar 17」「Tue, Jan 5, 2027」）。
        string Dated(string baseKey) => c.Day is not { } day ? "" : LongDate(day, day.Year == today.Year ? $"{baseKey}_this_year" : baseKey);
        var date = Dated("date_field.date_detail");
        var (title, detail) = c.Label switch
        {
            CandidateLabel.Today => (L10n.Text("when.label.today"), date),
            CandidateLabel.Tomorrow => (L10n.Text("section.tomorrow"), date),
            CandidateLabel.Evening => (L10n.Text("when.label.evening"), date),
            CandidateLabel.Someday => (L10n.Text("when.label.someday"), date),
            CandidateLabel.Anytime => (L10n.Text("when.label.anytime"), date),
            CandidateLabel.Offset(1, var unit) => (L10n.Text($"date_field.offset.{unit}_one"), date),
            CandidateLabel.Offset(var count, var unit) => (L10n.Format($"date_field.offset.{unit}", count), date),
            CandidateLabel.Date => (Dated("date_field.date_title"), c.Day is { } day ? InDays(today.DaysUntil(day)) : ""),
        };
        if (c.Time is { } time) title = L10n.Format("date_field.at_time", title, time);
        if (c.TimeIgnored) detail = L10n.Format("date_field.detail_join", detail, L10n.Text("date_field.no_time"));
        return new DateSuggestionText(title, detail);
    }

    private static string InDays(int days) => days switch
    {
        0 => L10n.Text("when.label.today"),
        1 => L10n.Text("date_field.in_one_day"),
        _ => L10n.Format("date_field.in_days", days),
    };

    /// 资源里的模板：{weekday}（周二 / Tue）、{mon}（Mar）、{month}、{day}、{year}。
    /// `weekday`：星期几用哪个资源，不传是短的那一套。
    internal static string LongDate(LocalDay day, string key, string? weekday = null, Localizer? localizer = null)
    {
        localizer ??= L10n.Current;
        // 和日子连着写的月份缩写：俄语等语言里和单独写时的词形不同（Foundation 的 shortMonthSymbols 就是这一套）。
        var months = CultureInfo.GetCultureInfo(localizer.Chain.FirstOrDefault() ?? "en").DateTimeFormat.AbbreviatedMonthGenitiveNames;
        var mon = day.Month is >= 1 and <= 12 ? months[day.Month - 1] : Number(day.Month);
        return localizer[key]
            .Replace("{weekday}", localizer[weekday ?? $"date.weekday.{day.Weekday}"])
            .Replace("{mon}", mon)
            .Replace("{month}", Number(day.Month))
            .Replace("{day}", Number(day.Day))
            .Replace("{year}", Number(day.Year));
    }

    private static string Number(int value) => value.ToString(CultureInfo.InvariantCulture);
}
