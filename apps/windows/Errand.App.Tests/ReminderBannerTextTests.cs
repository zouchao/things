using Errand.App.Commands;
using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.Tests;

/// C4：列表上方的未覆盖 / 错过提醒的提示文案（design.md §4.6：数量与最早时刻）。
/// 译自 apps/macos/Tests/ErrandListTests/ReminderBannerTextTests.swift。
[Collection(InterfaceLanguage.Name)]
public class ReminderBannerTextTests
{
    public ReminderBannerTextTests() => L10n.Current = new Localizer(["zh-Hans"]);

    [Fact]
    public void BannerTextNamesTheCountAndTheEarliestTime()
    {
        LocalDay today = new(2026, 12, 18);
        Assert.Null(ReminderBannerText.Uncovered(0, null, "rejected", today));
        Assert.Null(ReminderBannerText.Missed(0, null, today));
        Assert.Equal("系统里关掉了 Errand 的通知，3 个提醒不会弹出，最早 今天 20:00", ReminderBannerText.Uncovered(3, "2026-12-18T20:00", "permission_off", today));
        Assert.Equal("还没有允许 Errand 发通知，3 个提醒不会弹出，最早 今天 20:00", ReminderBannerText.Uncovered(3, "2026-12-18T20:00", "not_asked", today));
        Assert.Equal("系统没有收下 3 个提醒，最早 今天 20:00", ReminderBannerText.Uncovered(3, "2026-12-18T20:00", "rejected", today));
        Assert.Equal("系统没有收下 1 个提醒，最早 明天 09:00", ReminderBannerText.Uncovered(1, "2026-12-19T09:00", "rejected", today));
        Assert.Equal("系统没有收下 2 个提醒，最早 1月4日 09:30", ReminderBannerText.Uncovered(2, "2027-01-04T09:30", "rejected", today));
        Assert.Equal("错过了 2 个提醒，最早 今天 09:00", ReminderBannerText.Missed(2, "2026-12-18T09:00", today));
        L10n.Current = new Localizer(["en"]);
        Assert.Equal("macOS did not accept 3 reminders; earliest Today 20:00", ReminderBannerText.Uncovered(3, "2026-12-18T20:00", "rejected", today));
    }
}
