using Errand.App.CoreStore;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// N43：Find Items 和三条补齐命令的绑定层——只验证类型转换。筛选和排序的规则在核心 tests/find.rs。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/FindStoreTests.swift。
public class FindStoreTests
{
    private static readonly LocalDay D = new(2026, 12, 18);

    /// 本地时刻（核心的提醒按本地墙上时间比较）。
    private static DateTimeOffset At(int day, int hour, int minute = 0) => new(new DateTime(2026, 12, day, hour, minute, 0, DateTimeKind.Local));

    [Fact]
    public void FindSortsByTitleAndClampsTheLimit()
    {
        using var store = InMemory(D);
        foreach (var title in new[] { "banana", "Apple", "cherry" }) store.Create(title, V.Inbox);
        Assert.Equal(["Apple", "banana", "cherry"], store.FindItems(new FindItemsQuery { Sort = FindSort.Title }).Select(id => store.Task(id).Title));
        Assert.Equal(2, store.FindItems(new FindItemsQuery { Limit = 2 }).Count);
        Assert.Equal(3, store.FindItems(new FindItemsQuery { Limit = 9999 }).Count);
        Assert.Empty(store.FindItems(new FindItemsQuery { Limit = 0 }));
        Assert.Empty(store.FindItems(new FindItemsQuery { Limit = -1 }));
        Assert.Empty(store.FindItems(new FindItemsQuery { Kind = FindKind.Project }));
    }

    [Fact]
    public void CreationAndCompletionRangesCrossTheBindingAsMilliseconds()
    {
        using var store = InMemory(D);
        var a = store.Create("甲", V.Inbox);
        var b = store.Create("乙", V.Inbox);
        store.SetCreationDate([a], At(1, 10));
        store.SetCreationDate([b], At(3, 10));
        Assert.Equal(At(1, 10), store.ItemInfo(a).CreatedAt);
        Assert.Equal([a], store.FindItems(new FindItemsQuery { Creation = new InstantRange(To: At(2, 0)) }));
        Assert.Equal([b], store.FindItems(new FindItemsQuery { Creation = new InstantRange(From: At(2, 0)) }));
        // 完成日期带上本地日：日志分组跟着走。
        store.SetStatus([a], ItemStatus.Completed);
        store.SetCompletionDate([a], At(1, 15, 30));
        Assert.Equal(At(1, 15, 30), store.ItemInfo(a).ClosedAt);
        Assert.Equal(new LocalDay(2026, 12, 1), store.Task(a).ClosedDay);
        Assert.Equal([a], store.FindItems(new FindItemsQuery { Completion = new InstantRange(At(1, 15, 30), At(1, 15, 30)) }));
        AssertFails("invalid_argument", () => store.SetCompletionDate([b], At(1, 10))); // 未关闭的项不能改完成时间
    }

    [Fact]
    public void ReminderRangeUsesLocalWallClock()
    {
        using var store = InMemory(D);
        var early = store.Create("早上", V.Inbox);
        var late = store.Create("晚上", V.Inbox);
        store.SetWhen([early, late], On(D));
        store.SetReminder([early], "09:00");
        store.SetReminder([late], "20:30");
        Assert.Equal([late], store.FindItems(new FindItemsQuery { Reminder = new InstantRange(From: At(18, 12)) }));
        Assert.Equal([early], store.FindItems(new FindItemsQuery { Reminder = new InstantRange(To: At(18, 12)) }));
        Assert.Equal("2026-12-18T20:30", CoreTaskStore.LocalStamp(At(18, 20, 30)));
        store.ClearReminder([late]);
        Assert.Null(store.Task(late).ReminderTime);
    }

    [Fact]
    public void DeleteForeverIsOneUndoStepAndDuplicateTakesHeadings()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("搬家");
        var h = store.CreateHeading("打包", p);
        var box = store.Create("订纸箱", V.Heading(h));
        var copy = store.Duplicate([h]);
        Assert.Equal(2, store.Headings(p).Count);
        Assert.Equal(copy, store.Headings(p)[1].Id);
        store.Undo();
        Assert.Single(store.Headings(p));

        store.DeleteForever([h]);
        AssertFails("not_found", () => store.Task(box));
        Assert.Empty(store.Headings(p));
        Assert.Equal("todo.delete_forever", store.History.UndoCommandId);
        store.Undo();
        Assert.Equal("订纸箱", store.Task(box).Title);
    }

    /// 每个筛选字段都传到了对的位置（C# 的参数都是字符串，传错位编译器看不出来）。
    [Fact]
    public void EveryFilterReachesItsOwnField()
    {
        using var store = InMemory(D);
        var area = store.CreateArea("工作");
        var p = store.CreateProject("项目", area);
        var tag = store.CreateTag("客户", [p]);
        var child = store.Create("标题字", "备注字", V.Project(p), null);
        var tagged = store.Create("带标签", V.Inbox);
        store.EditTags([tagged], [tag], []);
        var evening = store.Create("晚上", V.Today);
        store.SetWhen([evening], On(D, evening: true));
        store.SetDeadline([evening], D.AddingDays(3));
        var someday = store.Create("某天", V.Someday);
        var done = store.Create("完成", V.Anytime);
        store.SetStatus([done], ItemStatus.Completed);

        void Finds(FindItemsQuery query, params string[] expected) => AssertSet(expected, store.FindItems(query));
        Finds(new() { Title = "标题字" }, child);
        Finds(new() { Notes = "备注字" }, child);
        Finds(new() { ParentId = p }, child);
        Finds(new() { Id = child }, child);
        Finds(new() { IsInbox = true }, tagged);
        Finds(new() { TagId = tag, Kind = FindKind.Todo }, tagged);
        Finds(new() { AllMatchingTagId = tag, Kind = FindKind.Todo }, tagged, child);
        Finds(new() { Start = FindStart.Someday }, someday);
        Finds(new() { Start = FindStart.OnDate }, evening);
        Finds(new() { StartDate = D }, evening);
        Finds(new() { Evening = true }, evening);
        Finds(new() { Deadline = D.AddingDays(3) }, evening);
        Finds(new() { Status = ItemStatus.Completed }, done);
        Finds(new() { IsLogged = true });
        Finds(new() { Kind = FindKind.Project }, p);
        Finds(new() { Title = "标题字", Modification = new(To: DateTimeOffset.UtcNow.AddDays(-1)) });
        Finds(new() { Title = "标题字", Modification = new(From: DateTimeOffset.UtcNow.AddDays(-1)) }, child);
    }

    [Theory]
    [InlineData(0, 0)]
    [InlineData(4999, 0)]
    [InlineData(5000, 1)]
    [InlineData(-4999, 0)]
    [InlineData(-5001, -1)]
    public void InstantsRoundToTheNearestMillisecond(long ticks, long milliseconds) =>
        Assert.Equal(milliseconds, CoreTaskStore.Milliseconds(DateTimeOffset.UnixEpoch.AddTicks(ticks)));
}
