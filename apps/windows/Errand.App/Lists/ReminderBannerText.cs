// 列表上方的未覆盖 / 错过提醒的提示文案（design.md §4.6：显示未覆盖数量与最早未覆盖时间）。
// 移植自 apps/macos/Sources/ErrandList/ReminderBannerText.swift。
using Errand.App.Store;

namespace Errand.App.Lists;

/// 「<原因>，N 个提醒……，最早 X」与错过汇总。`reason` 是 ReminderGap 的原始值（permission_off、not_asked、rejected）。
/// 时刻是本地墙钟 `YYYY-MM-DDTHH:MM`。
public static class ReminderBannerText
{
    public static string? Uncovered(int count, string? earliest, string reason, LocalDay today) =>
        count > 0 ? L10n.Format($"reminder.banner.uncovered.{reason}", count, When(earliest, today)) : null;

    public static string? Missed(int count, string? earliest, LocalDay today) =>
        count > 0 ? L10n.Format("reminder.banner.missed", count, When(earliest, today)) : null;

    /// 今天 / 明天 / 月日，加 HH:MM。
    public static string When(string? fire, LocalDay today)
    {
        if (fire?.Split('T', StringSplitOptions.RemoveEmptyEntries).LastOrDefault() is not { } time
            || LocalDay.Parse(fire[..Math.Min(10, fire.Length)]) is not { } day) return "";
        var date = day == today ? L10n.Text("section.today")
            : day == today.AddingDays(1) ? L10n.Text("section.tomorrow") : RowFormat.MonthDay(day);
        return $"{date} {time}";
    }
}
