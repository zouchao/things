// I4、N13：重复任务在列表和卡片里：模板、副本、期次的箭头，「重复」列表的分组和日期块，卡片的规则行和规则菜单。
// 译自 apps/macos/Tests/ErrandListTests/RepeatRowTests.swift；规则菜单在 Mac 的应用层测试里。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class RepeatListTests
{
    public RepeatListTests() => L10n.Current = new Localizer(["zh-Hans"]);

    /// 2026-12-21 周一。
    private static readonly LocalDay D = new(2026, 12, 21);
    private readonly CoreTaskStore store = InMemory(D);

    private string Template(string title, string rule, ViewID? view = null)
    {
        var id = store.Create(title, view ?? V.Anytime);
        store.SetRepeat(id, new RepeatSetting(RepeatMode.Schedule, rule));
        return id;
    }

    private ListHarness Open(ViewID view) => new(store, view);

    [Fact]
    public void TemplatesAndCopiesHaveTheirOwnArrow()
    {
        var p = store.CreateProject("意大利语");
        var t = Template("练习", "FREQ=DAILY", V.Project(p));
        var project = Open(V.Project(p));
        Assert.Equal(RepeatStyle.Template, project.Model.Rows[project.Row(t)].RepeatStyle);
        var today = Open(V.Today);
        Assert.Equal(RepeatStyle.Copy, today.Model.Rows[today.Row(store.RepeatCopies(t)[0].Id)].RepeatStyle);
    }

    [Fact]
    public void TheRepeatingListHasGroupsAPausedSectionAndADateChipPerRow()
    {
        var family = store.CreateArea("家庭");
        Template("倒垃圾", "FREQ=WEEKLY;BYDAY=TH");
        var later = Template("体检", "FREQ=YEARLY;BYMONTH=9;BYMONTHDAY=2", V.Area(family));
        store.PauseRepeat([Template("浇花", "FREQ=DAILY")]);
        var list = Open(V.Repeating);
        Assert.Equal(["[周四] 倒垃圾", "#家庭", "[9月2日] 体检", "#已暂停", "浇花"], list.Outline);
        Assert.Null(list.Model.Rows[list.Row(later)].ContainerTitle);
        // 别的列表里没有日期块（模板也列在所属领域里）。
        var area = Open(V.Area(family));
        Assert.Null(area.Model.Rows[area.Row(later)].DateChip);
    }

    /// 模板卡片有规则行；副本卡片没有，点「打开模板」跳到模板。
    [Fact]
    public void ATemplateCardShowsItsRuleAndACopyOpensItsTemplate()
    {
        var t = Template("例会", "FREQ=MONTHLY;BYDAY=3TU");
        var list = Open(V.Repeating);
        Assert.Equal("每月第三个周二", list.C.RuleText(t));
        store.PauseRepeat([t]);
        Assert.Equal(L10n.Format("repeat.rule_paused", "每月第三个周二"), list.C.RuleText(t));
        store.ResumeRepeat([t]);

        var copy = store.CreateNextOccurrence(t);
        var upcoming = Open(V.Upcoming);
        Assert.Null(upcoming.C.RuleText(copy));
        string? opened = null;
        upcoming.C.OnOpenTemplate = id => opened = id;
        upcoming.C.OpenTemplate(copy);
        Assert.Equal(t, opened);
    }

    /// 规则菜单：没有副本时「显示上一份」置灰；暂停了变成「恢复」。
    [Fact]
    public void TheRuleMenuFollowsTheStateOfTheRule()
    {
        var t = Template("例会", "FREQ=MONTHLY;BYDAY=3TU");
        var c = Open(V.Repeating).C;
        List<string> commands = [], revealed = [];
        c.OnRequestCommand = commands.Add;
        c.OnRevealCopy = revealed.Add;
        string[] Titles() => [.. c.RuleMenu(t).Select(i => i.Title)];
        string edit = L10n.Text("repeat.menu.edit"), next = L10n.Text("repeat.menu.create_next"), previous = L10n.Text("repeat.menu.show_previous"),
            pause = L10n.Text("repeat.menu.pause"), resume = L10n.Text("repeat.menu.resume"), stop = L10n.Text("repeat.menu.stop");
        Assert.Equal([edit, next, previous, "", pause, stop], Titles());
        Assert.Equal([true, true, false, true, true, true], c.RuleMenu(t).Select(i => i.Enabled));
        var copy = store.CreateNextOccurrence(t);
        foreach (var item in c.RuleMenu(t)) item.Run?.Invoke();
        Assert.Equal(["repeat.edit", "repeat.create_next", "repeat.pause", "repeat.stop"], commands);
        Assert.Equal([copy], revealed);
        store.PauseRepeat([t]);
        Assert.Equal([edit, next, previous, "", resume, stop], Titles());
    }

    /// 行菜单的「重复」子菜单（N13）：都是模板或期次才有；几项时只有暂停、恢复、停止。
    [Fact]
    public void TheRepeatSubmenuIsForTemplatesAndOccurrencesOnly()
    {
        var a = Template("甲", "FREQ=DAILY");
        var b = Template("乙", "FREQ=DAILY");
        var list = Open(V.Repeating);
        Assert.Null(list.C.RepeatSubmenu());
        list.C.SelectIds([a]);
        Assert.Equal(6, list.C.RepeatSubmenu()?.Count);
        list.C.SelectIds([a, b]);
        Assert.Equal(new[] { "pause", "resume", "stop" }.Select(k => L10n.Text($"repeat.menu.{k}")), list.C.RepeatSubmenu()!.Select(i => i.Title));
        list.C.Show(V.Anytime);
        list.C.SelectIds([store.Create("普通", V.Anytime)]);
        Assert.Null(list.C.RepeatSubmenu());
    }

    /// 重复项目（模板）用箭头代替进度饼；待办模板照旧有复选框。
    [Fact]
    public void ATemplateProjectIsMarkedInItsAreaAndTheRepeatingList()
    {
        var area = store.CreateArea("家庭");
        var plain = store.CreateProject("装修", area);
        var monthly = store.CreateProject("月度复盘", area);
        store.SetRepeat(monthly, new RepeatSetting(RepeatMode.Schedule, "FREQ=MONTHLY;BYMONTHDAY=1"));
        foreach (var view in new[] { V.Area(area), V.Repeating })
        {
            var list = Open(view);
            var row = list.Model.Rows[list.Row(monthly)];
            Assert.NotNull(row.ProjectProgress);
            Assert.Equal(RepeatStyle.Template, row.RepeatStyle);
        }
        var page = Open(V.Area(area));
        Assert.Null(page.Model.Rows[page.Row(plain)].RepeatStyle);
    }

    /// 计划里提前勾掉一期：播报说明完成的是哪一期。（C# 另加：Mac 在应用层测试里。）
    [Fact]
    public void CompletingAnOccurrenceEarlySaysWhichOne()
    {
        Template("倒垃圾", "FREQ=WEEKLY;BYDAY=TH");
        var list = Open(V.Upcoming);
        list.C.ToggleStatus([list.Model.TaskRows.First().Id], cancel: false);
        Assert.Equal(L10n.Format("repeat.completed_early", "12月24日"), list.C.LastAnnouncement);
    }

    /// 今天这一期按时完成，不算提前。（C# 另加。）
    [Fact]
    public void CompletingTodaysOccurrenceIsNotEarly()
    {
        Template("浇花", "FREQ=WEEKLY;BYDAY=MO");
        var list = Open(V.Today);
        list.C.ToggleStatus([list.Model.TaskRows.Single().Id], cancel: false);
        Assert.Equal("已完成 浇花", list.C.LastAnnouncement);
    }
}
