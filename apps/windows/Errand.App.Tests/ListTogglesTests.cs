// L3：Things 列表里的「显示 / 隐藏」开关都是列表里的一行灰字，就地展开或收起（Someday 的「Hide items from active
// projects」、项目的「Hide logged items」、「Show/Hide later items」）。
// 译自 apps/macos/Tests/ErrandListTests/ListTogglesTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class ListTogglesTests
{
    public ListTogglesTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);

    private ListHarness Open(ViewID view) => new(store, view);

    /// Things 默认展开（3.7.4），展开状态保留。
    [Fact]
    public void SomedayShowsItemsFromActiveProjectsUnderAToggleThatHidesThem()
    {
        var reading = store.CreateProject("reading list", store.CreateArea("Studying"));
        store.SetWhen([store.Create("Clean Architecture", V.Project(reading))], new When.Someday());
        store.SetWhen([store.Create("试一下 Notion Boost", V.Anytime)], new When.Someday());
        var list = Open(V.Someday);
        Assert.Equal(["试一下 Notion Boost", "~隐藏活动项目里的项", "#reading list", "Clean Architecture"], list.Outline);
        list.Press("隐藏活动项目里的项");
        Assert.Equal(["试一下 Notion Boost", "~显示活动项目里的项"], list.Outline);
        list.C.Show(V.Anytime);
        list.C.Show(V.Someday);
        Assert.Equal(["试一下 Notion Boost", "~显示活动项目里的项"], list.Outline);
    }

    [Fact]
    public void AProjectEndsWithShowLoggedItemsThatUnfoldsInPlace()
    {
        store.SetLogMode(LogMode.Immediate);
        var p = store.CreateProject("Go 夜读");
        store.Create("还没做", V.Project(p));
        store.SetStatus([store.Create("确定分享时间", V.Project(p))], ItemStatus.Completed);
        var list = Open(V.Project(p));
        Assert.Equal(["还没做", "~显示已归档的项"], list.Outline);
        list.Press("显示已归档的项");
        Assert.Equal(["还没做", "~隐藏已归档的项", "确定分享时间"], list.Outline);
        var logged = list.Model.TaskRows.Last();
        Assert.Equal(ItemStatus.Completed, logged.Status);
        Assert.Equal("今天", logged.ClosedDate);
        list.Press("隐藏已归档的项");
        Assert.Equal(["还没做", "~显示已归档的项"], list.Outline);
    }

    /// 一套规则两种显示（L2 + L3）：打开的项目折在「显示已归档的项」后面；已完成的项目直接列出打勾的任务，没有这一行。
    [Fact]
    public void AClosedProjectListsItsLoggedToDosTickedWithoutTheToggle()
    {
        store.SetLogMode(LogMode.Immediate);
        var p = store.CreateProject("Go 夜读");
        var a = store.Create("检查 b 站", V.Project(p));
        var b = store.Create("确定分享时间", V.Project(p), a);
        foreach (var id in new[] { a, b, p }) store.SetStatus([id], ItemStatus.Completed);
        store.ArchiveCompleted();
        var list = Open(V.Project(p));
        Assert.DoesNotContain(list.Model.Rows, r => r.Kind == TaskListRowKind.Toggle);
        AssertSet(["检查 b 站", "确定分享时间"], list.TaskTitles);
        Assert.All(list.Model.TaskRows, r => Assert.Equal((ItemStatus.Completed, "今天"), (r.Status, r.ClosedDate)));
    }

    /// 开关和 `view.toggle_later` 改的是同一个偏好：所有项目、领域共用。
    [Fact]
    public void LaterItemsAreBelowTheActiveOnesWithTheToggleBetween()
    {
        var p = store.CreateProject("p");
        var later = store.Create("以后", V.Project(p));
        store.SetWhen([later], On(D.AddingDays(3)));
        store.Create("现在", V.Project(p), later);
        var list = Open(V.Project(p));
        Assert.Equal(["现在", "~隐藏以后的项", "[周一] 以后"], list.Outline);
        Assert.Equal(1, list.C.Header.LaterCount);
        list.Press("隐藏以后的项");
        Assert.True(store.HideLater());
        Assert.Equal(["现在", "~显示以后的 1 项"], list.Outline);
        list.Press("显示以后的 1 项");
        Assert.False(store.HideLater());
        // 系统列表没有这一行。
        list.C.Show(V.Anytime);
        Assert.DoesNotContain(list.Model.Rows, r => r.Kind == TaskListRowKind.Toggle);
    }

    [Fact]
    public void TheToggleRowCannotBeSelected()
    {
        var p = store.CreateProject("p");
        store.SetWhen([store.Create("以后", V.Project(p))], new When.Someday());
        var list = Open(V.Project(p));
        list.Press("隐藏以后的项");
        Assert.Equal(["~显示以后的 1 项"], list.Outline);
        Assert.False(list.C.CanSelect(0));
    }

    /// 链接定位到以后的项（N30）：只在这个列表里展开，偏好不动，换列表就收起；这时按开关是收起。（C# 另加，Mac 在应用层测试里。）
    [Fact]
    public void ShowingLaterItemsHereLeavesThePreferenceAlone()
    {
        var p = store.CreateProject("p");
        store.SetWhen([store.Create("以后", V.Project(p))], new When.Someday());
        store.SetHideLater(true);
        var list = Open(V.Project(p));
        list.C.ShowLaterHere();
        Assert.Equal(["~隐藏以后的项", "以后"], list.Outline);
        Assert.True(store.HideLater());
        list.C.ToggleLater();
        Assert.Equal(["~显示以后的 1 项"], list.Outline);
        Assert.True(store.HideLater());
        list.C.ShowLaterHere();
        list.C.Show(V.Inbox);
        list.C.Show(V.Project(p));
        Assert.Equal(["~显示以后的 1 项"], list.Outline);
    }
}
