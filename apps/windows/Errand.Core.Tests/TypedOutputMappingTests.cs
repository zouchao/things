// N58 Stage 3：输出枚举的完整性守卫（仿 N57 的 TypedInputMappingTests）。
// - 每个 `TypedOutputs.Spelling` 的 switch 都没有 default：绑定加一个变体就触发 CS8509（本项目当错误）。
// - 下面的表再核对**每一个变体都在表里**、拼写和契约一致、且不重复：漏一个变体这条测试红。
// - Find 的四个筛选既是输出拼写也是入参（样例是字符串），两个方向都往返一遍。

using Errand.Core;

namespace Errand.Core.Tests;

public class TypedOutputMappingTests
{
    /// 表覆盖枚举的每一个变体，拼写逐条相同且不重复。
    private static void Covers<T>(IEnumerable<(T Value, string Spelling)> table, Func<T, string> spelling)
        where T : struct, Enum
    {
        var values = Enum.GetValues<T>();
        var listed = table.ToArray();
        Assert.Equal(values.Length, listed.Length);
        foreach (var v in values) Assert.Contains(v, listed.Select(x => x.Value));
        foreach (var (v, s) in listed) Assert.Equal(s, spelling(v));
        Assert.Equal(listed.Length, listed.Select(x => x.Spelling).Distinct().Count());
    }

    /// N59：变更通知的七个系统视图。
    [Fact]
    public void EveryViewVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiView.Inbox, "inbox"), (FfiView.Today, "today"), (FfiView.Upcoming, "upcoming"),
            (FfiView.Anytime, "anytime"), (FfiView.Someday, "someday"), (FfiView.Logbook, "logbook"),
            (FfiView.Trash, "trash"),
        }, TypedOutputs.Spelling);

    /// N59：三个派生视图（「重复」「明天」「所有项目」），拼写就是特殊列表键。
    [Fact]
    public void EveryDerivedViewVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiDerivedView.Repeating, "repeating"), (FfiDerivedView.Tomorrow, "tomorrow"),
            (FfiDerivedView.AllProjects, "all_projects"),
        }, TypedOutputs.Spelling);

    [Fact]
    public void EveryItemKindVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiItemKind.Todo, "todo"), (FfiItemKind.Project, "project"), (FfiItemKind.Note, "note"),
        }, TypedOutputs.Spelling);

    [Fact]
    public void EverySearchHitKindVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiSearchHitKind.Todo, "todo"), (FfiSearchHitKind.Project, "project"),
            (FfiSearchHitKind.Note, "note"), (FfiSearchHitKind.Area, "area"),
            (FfiSearchHitKind.Heading, "heading"), (FfiSearchHitKind.Tag, "tag"),
        }, TypedOutputs.Spelling);

    /// 两值状态只有开放和完成：取消在核心里已经折叠成完成。
    [Fact]
    public void EveryStatusVariantIsInTheSpellingTable() => Covers(
        new[] { (FfiStatus.Open, "open"), (FfiStatus.Completed, "completed") }, TypedOutputs.Spelling);

    [Fact]
    public void EveryItemStatusVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiItemStatus.Open, "open"), (FfiItemStatus.Completed, "completed"),
            (FfiItemStatus.Canceled, "canceled"),
        }, TypedOutputs.Spelling);

    [Fact]
    public void EveryStartBucketVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiStartBucket.Inbox, "inbox"), (FfiStartBucket.Anytime, "anytime"),
            (FfiStartBucket.Someday, "someday"), (FfiStartBucket.Dated, "dated"),
        }, TypedOutputs.Spelling);

    [Fact]
    public void EveryRepeatKindVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiRepeatKind.Template, "template"), (FfiRepeatKind.Copy, "copy"),
            (FfiRepeatKind.Forecast, "forecast"),
        }, TypedOutputs.Spelling);

    [Fact]
    public void EveryRepeatStateVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiRepeatState.Active, "active"), (FfiRepeatState.Waiting, "waiting"),
            (FfiRepeatState.Paused, "paused"), (FfiRepeatState.Stopped, "stopped"),
        }, TypedOutputs.Spelling);

    [Fact]
    public void EverySnapshotKindVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiSnapshotKind.Daily, "daily"), (FfiSnapshotKind.PreMigration, "pre_migration"),
            (FfiSnapshotKind.PreRestore, "pre_restore"),
        }, TypedOutputs.Spelling);

    [Fact]
    public void EveryGroupVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiGroup.Create, "create"), (FfiGroup.Edit, "edit"), (FfiGroup.Select, "select"),
            (FfiGroup.Move, "move"), (FfiGroup.Dates, "dates"), (FfiGroup.Tags, "tags"),
            (FfiGroup.Navigate, "navigate"), (FfiGroup.Window, "window"),
        }, TypedOutputs.Spelling);

    [Fact]
    public void EveryScopeVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiScope.TextEditing, "text_editing"), (FfiScope.Popover, "popover"),
            (FfiScope.List, "list"), (FfiScope.Window, "window"),
        }, TypedOutputs.Spelling);

    [Fact]
    public void EveryMilestoneVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiMilestone.M1, "m1"), (FfiMilestone.M2, "m2"),
            (FfiMilestone.M3, "m3"), (FfiMilestone.V11, "v1.1"),
        }, TypedOutputs.Spelling);

    [Fact]
    public void EveryFindKindVariantRoundTripsThroughTheFixtureSpelling()
    {
        Covers(new[]
        {
            (FfiFindKind.Todo, "todo"), (FfiFindKind.Heading, "heading"),
            (FfiFindKind.Project, "project"), (FfiFindKind.Area, "area"),
        }, TypedOutputs.Spelling);
        foreach (var v in Enum.GetValues<FfiFindKind>())
            Assert.Equal(v, TypedInputs.FindKind(TypedOutputs.Spelling(v)));
    }

    [Fact]
    public void EveryFindStartVariantRoundTripsThroughTheFixtureSpelling()
    {
        Covers(new[]
        {
            (FfiFindStart.OnDate, "on_date"), (FfiFindStart.Anytime, "anytime"),
            (FfiFindStart.Someday, "someday"),
        }, TypedOutputs.Spelling);
        foreach (var v in Enum.GetValues<FfiFindStart>())
            Assert.Equal(v, TypedInputs.FindStart(TypedOutputs.Spelling(v)));
    }

    [Fact]
    public void EveryFindSortVariantRoundTripsThroughTheFixtureSpelling()
    {
        Covers(new[]
        {
            (FfiFindSort.Title, "title"), (FfiFindSort.Start, "start"),
            (FfiFindSort.Reminder, "reminder"), (FfiFindSort.Deadline, "deadline"),
            (FfiFindSort.Completion, "completion"), (FfiFindSort.Creation, "creation"),
            (FfiFindSort.Modification, "modification"), (FfiFindSort.Random, "random"),
        }, TypedOutputs.Spelling);
        foreach (var v in Enum.GetValues<FfiFindSort>())
            Assert.Equal(v, TypedInputs.FindSort(TypedOutputs.Spelling(v)));
    }

    /// 复用的三个入参枚举现在也出现在输出上：拼写和 N57 的入参侧一致。
    [Fact]
    public void ReusedEnumsKeepTheirInputSpelling()
    {
        foreach (var v in Enum.GetValues<FfiItemStatus>())
            Assert.Equal(v, TypedInputs.ItemStatus(TypedOutputs.Spelling(v)));
        foreach (var v in Enum.GetValues<FfiRepeatMode>())
            Assert.Equal(v, TypedInputs.RepeatMode(TypedOutputs.Spelling(v)));
        foreach (var v in Enum.GetValues<FfiLogMode>())
            Assert.Equal(v, TypedInputs.LogMode(TypedOutputs.Spelling(v)));
    }
}
