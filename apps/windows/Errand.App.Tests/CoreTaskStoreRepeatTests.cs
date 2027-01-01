using Errand.App.CoreStore;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// C1：重复入口。业务规则由 core/errand-core/tests/repeat.rs 覆盖，这里只验证类型转换、行的重复身份，
/// 以及「勾选预测行或模板 = 提前完成该期次」走对命令。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/CoreTaskStoreRepeatTests.swift。
public class CoreTaskStoreRepeatTests
{
    private static readonly LocalDay D = new(2026, 12, 18), Monday = new(2026, 12, 21), Rent = new(2027, 1, 15);
    private static readonly RepeatSetting Mondays = new(RepeatMode.Schedule, "FREQ=WEEKLY;BYDAY=MO");

    private static string Template(CoreTaskStore store, RepeatSetting setting, string title = "例会")
    {
        var id = store.Create(title, V.Anytime);
        store.SetRepeat(id, setting);
        return id;
    }

    private static TaskRow Forecast(CoreTaskStore store) => store.Query(V.Upcoming).Rows.First(r => r.RepeatBadge?.IsForecast == true);

    [Fact]
    public void SettingARepeatMakesATemplateWithForecastRowsInUpcoming()
    {
        using var store = InMemory(D);
        var t = Template(store, Mondays);
        var rule = store.RepeatRule(t);
        Assert.Equal(new RepeatBadge.Template(rule.Id), store.Task(t).RepeatBadge);
        Assert.DoesNotContain(t, store.Ids(V.Anytime)); // 模板不是待办
        Assert.Equal((t, RepeatState.Active, Monday), (rule.TemplateId, rule.State, rule.NextDate));
        var forecast = Forecast(store);
        Assert.Equal(On(Monday), forecast.When);
        Assert.Equal(new RepeatBadge.Forecast(t, Monday), forecast.RepeatBadge);
        Assert.Equal(t, forecast.RepeatBadge?.TemplateId);
        Assert.Equal(Monday, forecast.RepeatBadge?.Occurrence);
        Assert.Equal((t, Monday), CoreTaskStore.ForecastKey(forecast.Id));
        Assert.Null(CoreTaskStore.ForecastKey(t));
        Assert.Equal([t], store.RepeatTemplates().Select(r => r.Id));
    }

    [Fact]
    public void CheckingAForecastRowCompletesThatOccurrenceEarlyAsOneUndoStep()
    {
        using var store = InMemory(D);
        Template(store, Mondays);
        store.SetStatus([Forecast(store).Id], ItemStatus.Completed);
        var copy = store.Query(V.Upcoming).Rows.First(r => r.RepeatBadge?.IsCopy == true);
        Assert.Equal(ItemStatus.Completed, copy.Status);
        Assert.Equal(Monday, copy.RepeatBadge?.Occurrence);
        Assert.Equal("repeat.complete_occurrence", store.History.UndoCommandId);
        store.Undo();
        Assert.DoesNotContain(copy.Id, store.Ids(V.Upcoming));
    }

    [Fact]
    public void CheckingTheTemplateCompletesTheNearestOccurrence()
    {
        using var store = InMemory(D);
        var t = Template(store, Mondays);
        store.SetStatus([t], ItemStatus.Completed);
        Assert.Equal(ItemStatus.Open, store.Task(t).Status);
        Assert.Equal([ItemStatus.Completed], store.RepeatCopies(t).Select(r => r.Status));
    }

    [Fact]
    public void PauseResumeStopSkipAndCreateNext()
    {
        using var store = InMemory(D);
        var t = Template(store, Mondays);
        store.SkipOccurrence(t, Monday);
        var next = store.CreateNextOccurrence(t);
        Assert.Equal(new LocalDay(2026, 12, 28), store.Task(next).RepeatBadge?.Occurrence);
        store.PauseRepeat([t]);
        Assert.Equal(RepeatState.Paused, store.RepeatRule(t).State);
        Assert.DoesNotContain(store.Query(V.Upcoming).Rows, r => r.RepeatBadge?.IsForecast == true);
        store.ResumeRepeat([t]);
        Assert.Equal(RepeatState.Active, store.RepeatRule(t).State);
        store.StopRepeat([t]);
        Assert.Null(store.Task(t).RepeatBadge);
        Assert.True(store.Task(next).RepeatBadge?.IsCopy); // 已有的副本留着
        AssertFails("not_found", () => store.RepeatRule(t));
    }

    [Fact]
    public void PreviewAndRuleEditing()
    {
        using var store = InMemory(D);
        var p = store.RepeatPreview(new RepeatSetting(RepeatMode.Schedule, "FREQ=MONTHLY;BYMONTHDAY=15", LeadDays: 5));
        Assert.Equal(4, p.Count);
        Assert.Equal(new RepeatPreviewItem(Rent, new LocalDay(2027, 1, 10), Rent), p[0]);
        Assert.Equal([new LocalDay(2026, 12, 25)],
            store.RepeatPreview(new RepeatSetting(RepeatMode.AfterCompletion, "FREQ=WEEKLY")).Select(i => i.Appear));
        AssertFails("invalid_argument", () => store.RepeatPreview(new RepeatSetting(RepeatMode.Schedule, "FREQ=NOPE")));
        var t = Template(store, Mondays);
        store.EditRepeat(t, new RepeatSetting(RepeatMode.Schedule, "FREQ=WEEKLY;BYDAY=WE"));
        Assert.Equal("FREQ=WEEKLY;BYDAY=WE", store.RepeatRule(t).Setting.Rule);
        Assert.Equal([new LocalDay(2026, 12, 23), new LocalDay(2026, 12, 30)],
            store.Occurrences(D, new LocalDay(2026, 12, 31)).Select(o => o.Occurrence));
    }

    /// 规则的每个字段都读得回来（Mac 上由重复面板的测试覆盖）。
    [Fact]
    public void TheWholeSettingComesBack()
    {
        using var store = InMemory(D);
        var t = Template(store, new RepeatSetting(RepeatMode.Schedule, "FREQ=MONTHLY;BYMONTHDAY=15;COUNT=3", D, LeadDays: 5, ReminderTime: "09:00"));
        var rule = store.RepeatRule(t);
        Assert.Equal(new RepeatSetting(RepeatMode.Schedule, "FREQ=MONTHLY;BYMONTHDAY=15", D, 5, "09:00"), rule.Setting);
        Assert.Equal(3, rule.Remaining);
        Assert.Null(rule.Until);
        store.EditRepeat(t, new RepeatSetting(RepeatMode.Schedule, "FREQ=MONTHLY;BYMONTHDAY=15;UNTIL=20270601"));
        Assert.Equal(new LocalDay(2027, 6, 1), store.RepeatRule(t).Until);
        Assert.Null(store.RepeatRule(t).Remaining);
        var o = store.Occurrences(D, Rent)[0];
        Assert.Equal((rule.Id, t, "例会", Rent, Rent), (o.RuleId, o.TemplateId, o.Title, o.Occurrence, o.Appear));
    }

    [Fact]
    public void DayClockReportsGeneratedCopies()
    {
        using var store = InMemory(D);
        store.Notify(SystemEvent.Launch);
        Template(store, new RepeatSetting(RepeatMode.Schedule, "FREQ=DAILY"));
        store.SetToday(new LocalDay(2026, 12, 20));
        var report = store.Notify(SystemEvent.Tick);
        Assert.Equal(2, report.Generated.Count);
        Assert.True(report.DayChanged);
        Assert.True(report.ReconcileReminders);
        Assert.Equal(new LocalDay(2026, 12, 20), report.Today);
    }

    /// 「重复」列表（I4）：分组像随时（先是不属于领域和项目的，再按侧栏顺序），组内按下一次出现，
    /// 暂停的在最后的「已暂停」组；行带下一次出现日。重复命令通知「重复」列表重查。
    [Fact]
    public void TheRepeatingListIsGroupedOrderedAndHasAPausedSection()
    {
        using var store = InMemory(new LocalDay(2026, 12, 21));
        var family = store.CreateArea("家庭");
        var checkup = store.Create("体检", V.Area(family));
        Template(store, new RepeatSetting(RepeatMode.Schedule, "FREQ=MONTHLY;BYMONTHDAY=1"), "交房租");
        Template(store, new RepeatSetting(RepeatMode.Schedule, "FREQ=WEEKLY;BYDAY=TH"), "倒垃圾");
        store.SetRepeat(checkup, new RepeatSetting(RepeatMode.Schedule, "FREQ=YEARLY;BYMONTH=9;BYMONTHDAY=2"));
        var paused = Template(store, new RepeatSetting(RepeatMode.Schedule, "FREQ=DAILY"), "浇花");
        var changes = store.Changes();
        store.PauseRepeat([paused]);
        Assert.Contains(V.Repeating, changes[^1].Views);

        var result = store.Query(V.Repeating);
        Assert.Equal(V.Repeating, result.View);
        Assert.Equal([Plain, new TaskSectionKind.Container(ContainerKind.Area, family, "家庭"), new TaskSectionKind.Paused()],
            result.Sections.Select(s => s.Kind));
        Assert.Equal([["倒垃圾", "交房租"], ["体检"], ["浇花"]], store.TitlesBySection(V.Repeating));
        var rows = result.Rows.ToDictionary(r => r.Title);
        Assert.Equal(new LocalDay(2026, 12, 24), rows["倒垃圾"].NextAppear);
        Assert.Equal(new LocalDay(2027, 9, 2), rows["体检"].NextAppear);
        Assert.Null(rows["浇花"].NextAppear);
        Assert.All(result.Rows, r => Assert.True(r.RepeatBadge?.IsTemplate));
        // 列表页（标签筛选）走同一个查询。
        Assert.Equal(result, store.Page(V.Repeating, new ListFilter()).Result);
    }

    private static string RentTemplate(CoreTaskStore store, int? leadDays)
    {
        var t = store.Create("交房租", "每月 15 日", V.Anytime, null);
        store.SetRepeat(t, new RepeatSetting(RepeatMode.Schedule, "FREQ=MONTHLY;BYMONTHDAY=15", LeadDays: leadDays, ReminderTime: "09:00"));
        return t;
    }

    /// 预测行的当前值就是核心合成的那一行：与计划视图里同一期**逐字段**相同（N56）。
    [Fact]
    public void RowOfAForecastRowIsTheCoreRowFieldForField()
    {
        using var store = InMemory(D);
        var t = RentTemplate(store, leadDays: 5);
        var id = $"{t}@{Rent}";
        var row = store.TaskOrForecast(id);
        Assert.Equal(store.Query(V.Upcoming).Rows.Single(r => r.Id == id), row);
        Assert.Equal(On(new LocalDay(2027, 1, 10)), row.When);
        Assert.Equal(Rent, row.Deadline);
        Assert.Equal("09:00", row.ReminderTime);
        Assert.Equal(new RepeatBadge.Forecast(t, Rent), row.RepeatBadge);
        Assert.Equal(ItemStatus.Open, row.Status);
    }

    /// 没有提前天数：出现日就是期次，没有截止日。
    [Fact]
    public void RowOfAForecastRowWithoutLeadDaysHasNoDeadline()
    {
        using var store = InMemory(D);
        var id = $"{RentTemplate(store, leadDays: null)}@{Rent}";
        var row = store.TaskOrForecast(id);
        Assert.Equal(store.Query(V.Upcoming).Rows.Single(r => r.Id == id), row);
        Assert.Equal(On(Rent), row.When);
        Assert.Null(row.Deadline);
        Assert.Equal("09:00", row.ReminderTime);
    }

    /// 合成的三个值：模板内容 + 期次 − 提前天数、有提前天数时期次是截止日、提醒取自规则。
    [Theory]
    [InlineData(5)]
    [InlineData(0)]
    [InlineData(null)]
    public void RowOfAForecastRowKeepsTheMathsSwiftUsedToDo(int? lead)
    {
        using var store = InMemory(D);
        var t = RentTemplate(store, lead);
        var row = store.TaskOrForecast($"{t}@{Rent}");
        var template = store.Task(t);
        var setting = store.RepeatRule(t).Setting;
        Assert.Equal(lead, setting.LeadDays);
        Assert.Equal(On(Rent.AddingDays(-(lead ?? 0))), row.When);
        Assert.Equal(lead is null ? null : Rent, row.Deadline);
        Assert.Equal(setting.ReminderTime, row.ReminderTime);
        Assert.Equal((template.Title, template.Notes, template.TagIds, template.Container, template.Checklist),
            (row.Title, row.Notes, row.TagIds, row.Container, row.Checklist));
    }

    /// 模板的当前值：日子是它下一期的（N27）。落实或跳过一期后往后走一期，和「重复」列表行首的日期块一致。
    [Fact]
    public void RowOfATemplateShowsItsNextOccurrence()
    {
        using var store = InMemory(D);
        var t = RentTemplate(store, leadDays: 5);
        LocalDay? Listed() => store.Query(V.Repeating).Rows.Single(r => r.Id == t).NextAppear;
        void Shows(LocalDay day)
        {
            Assert.Equal(On(day), store.TaskOrForecast(t).When);
            Assert.Equal(day, Listed());
        }
        Shows(new LocalDay(2027, 1, 10));
        store.CreateNextOccurrence(t);
        Shows(new LocalDay(2027, 2, 10));
        store.SkipOccurrence(t, new LocalDay(2027, 2, 15));
        Shows(new LocalDay(2027, 3, 10));
        // 暂停没有下一期：模板自己的日子不动。
        store.PauseRepeat([t]);
        Assert.Equal(store.Task(t).When, store.TaskOrForecast(t).When);
        Assert.Null(Listed());
    }

    [Fact]
    public void RowOfAPlainRowIsUnchanged()
    {
        using var store = InMemory(D);
        var plain = store.Create("买牛奶", V.Anytime);
        Assert.Equal(store.Task(plain), store.TaskOrForecast(plain));
    }

    // 以下 Mac 上由 ErrandAppTests、ErrandRemindersTests 覆盖。

    /// N27：把一期挪到日程里没有的日子要问；仅此一次、更新规则各是一步。
    [Fact]
    public void RedatingAnOccurrenceAsksThenMovesOneOrTheRule()
    {
        using var store = InMemory(D);
        var t = Template(store, Mondays);
        var forecast = Forecast(store).Id;
        var tuesday = Monday.AddingDays(1);
        var to = new RedateTarget.When(On(tuesday));
        Assert.Equal(new RescheduleQuestion(t, "例会", Monday, tuesday, tuesday), store.RescheduleQuestion([forecast], to));
        Assert.Equal(tuesday, store.RescheduleQuestion([forecast], new RedateTarget.Step(1))?.To);
        Assert.Equal(new LocalDay(2026, 12, 23), store.RescheduleQuestion([forecast], new RedateTarget.Text("wed"))?.To);
        Assert.Null(store.RescheduleQuestion([store.Create("普通", V.Today)], to));

        var copy = store.Redate([forecast], to)!;
        Assert.Equal(On(tuesday), store.Task(copy).When);
        Assert.Equal(Mondays.Rule, store.RepeatRule(t).Setting.Rule);
        store.Undo();

        store.UpdateRule([forecast], to);
        Assert.Contains("BYDAY=TU", store.RepeatRule(t).Setting.Rule);
        store.Undo();
        Assert.Equal(Mondays.Rule, store.RepeatRule(t).Setting.Rule);
    }

    /// 日期、截止日各按一天、一周前后移。
    [Theory]
    [InlineData(1)]
    [InlineData(-1)]
    [InlineData(7)]
    [InlineData(-7)]
    public void StepsMoveDatesAndDeadlines(int days)
    {
        using var store = InMemory(D);
        var start = D.AddingDays(20);
        var a = store.Create("A", V.Anytime);
        store.SetWhen([a], On(start));
        store.SetDeadline([a], start);
        store.Redate([a], new RedateTarget.Step(days));
        store.ShiftDeadline([a], days);
        Assert.Equal(On(start.AddingDays(days)), store.Task(a).When);
        Assert.Equal(start.AddingDays(days), store.Task(a).Deadline);
    }

    /// C4：对账的键、落实期次、规则找模板。
    [Fact]
    public void ReminderPlanningAndMaterialisingAnOccurrence()
    {
        using var store = InMemory(D);
        var a = store.Create("开会", V.Today);
        store.SetReminder([a], "20:00");
        var t = Template(store, Mondays with { ReminderTime = "09:00" });
        var rule = store.RepeatRule(t).Id;
        Assert.Equal(t, store.TemplateOfRule(rule));
        Assert.Null(store.TemplateOfRule("nope"));
        ReminderPlanEntry stale = new("item:gone", "旧的", "2026-12-18T21:00"), moved = new($"item:{a}", "开会", "2026-12-18T19:00");
        var plan = store.PlanReminders("2026-12-18T10:00", 480, [new OffsetTransition("2027-03-14T10:00", 540)], 64, [stale, moved]);
        Assert.Equal([new ReminderPlanEntry($"item:{a}", "开会", "2026-12-18T20:00")], plan.Update);
        Assert.Contains(new ReminderPlanEntry($"occurrence:{rule}:{Monday}", "例会", "2026-12-21T09:00"), plan.Add);
        Assert.Equal(["item:gone"], plan.Remove);
        Assert.Equal(plan.Desired, plan.Covered + plan.Uncovered);
        var copy = store.MaterialiseOccurrence(t, Monday.ToString());
        Assert.Equal(new RepeatBadge.Copy(t, Monday), store.Task(copy).RepeatBadge);
        Assert.Equal(copy, store.CompleteOccurrence(t, Monday));
        Assert.Equal(ItemStatus.Completed, store.Task(copy).Status);
    }
}
