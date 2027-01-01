// N44：链接里传多项时的特殊列表：成员就是给的那几项、按给定顺序、混着各种类型、只读、标签交集筛选。
// 译自 apps/macos/Tests/ErrandListTests/SpecialListTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class SpecialListTests
{
    public SpecialListTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 28);
    private readonly CoreTaskStore store = InMemory(D);

    private static ViewID Items(params ValueList<string> ids) => new ViewID.Items(ids);
    private ListHarness Open(params ValueList<string> ids) => new(store, Items(ids));

    [Fact]
    public void TheViewKeyRoundTrips()
    {
        Assert.Equal("items:a,b,c", Items("a", "b", "c").ToString());
        Assert.Equal(Items("a", "b", "c"), ViewID.Parse("items:a,b,c"));
        Assert.Null(ViewID.Parse("items:"));
        Assert.Equal("items:a", Items("a").ToString());
    }

    [Fact]
    public void ThePageListsExactlyTheGivenItemsInTheGivenOrder()
    {
        string a = store.Create("甲", V.Inbox), b = store.Create("乙", V.Anytime), c = store.Create("丙", V.Someday);
        Assert.Equal(["丙", "甲", "乙"], Open(c, a, b).Titles);
        Assert.Equal(["丙", "甲", "乙"], store.Titles(Items(c, a, b)));
    }

    [Fact]
    public void MixedKindsShareThePageAndKeepTheirRowLook()
    {
        var project = store.CreateProject("罗马度假");
        var todo = store.Create("订机票", "靠窗", V.Project(project), null);
        var note = store.Create("打包清单", V.Anytime);
        store.ConvertToNote([note]);
        TaskListRow[] rows = [.. Open(project, todo, note).Model.Rows];
        Assert.Equal(["罗马度假", "订机票", "打包清单"], rows.Select(r => r.Title));
        Assert.NotNull(rows[0].ProjectProgress);
        Assert.Equal([false, false, true], rows.Select(r => r.IsNote));
        Assert.Equal(("罗马度假", "靠窗"), (rows[1].ContainerTitle, rows[1].Notes));
    }

    [Fact]
    public void AnEmptySetIsAnEmptyReadOnlyPage()
    {
        store.Create("甲", V.Inbox);
        var list = Open();
        Assert.Empty(list.Titles);
        Assert.Empty(list.C.Header.Tags);
    }

    [Fact]
    public void TheSpecialListIsReadOnlyLikeTheTagPage()
    {
        foreach (var view in new[] { Items("a"), new ViewID.Tag("t") })
            Assert.Equal((false, false, false), (view.AllowsCreate, view.AllowsManualOrder, view.HasLaterItems));
    }

    /// 只读说的是「不能新建、不能排序」，卡片照常能开、能改——和标签页一样。
    [Fact]
    public void TheCardStillOpensAndEditsLikeOnTheTagPage()
    {
        var a = store.Create("甲", "原来的备注", V.Inbox, null);
        var tag = store.CreateTag("甲标签", [a]);
        foreach (var view in new[] { Items(a), new ViewID.Tag(tag) })
        {
            var opened = new ListHarness(store, view);
            opened.C.ExpandCard(a);
            Assert.Equal(a, opened.Model.ExpandedId);
        }
        var list = Open(a);
        store.Edit(a, "改过的", null);
        Assert.Equal(["改过的"], list.Titles);
        store.SetStatus([a], ItemStatus.Completed);
        Assert.Equal(ItemStatus.Completed, list.Model.Rows[0].Status);
    }

    [Fact]
    public void TheTitleIsErrandsOwnName()
    {
        Assert.Equal("显示的项", RowFormat.ListTitle(Items("a"), D, new Localizer(["zh-Hans"])));
        Assert.Equal("Shown Items", RowFormat.ListTitle(Items("a"), D, new Localizer(["en"])));
    }

    [Fact]
    public void TheTagBarFiltersTheSetByAllTheTags()
    {
        string both = store.Create("都有", V.Inbox), one = store.Create("只有甲", V.Inbox);
        string a = store.CreateTag("甲", [both, one]), b = store.CreateTag("乙", [both]);
        var list = Open(both, one);
        Assert.Equal(["甲", "乙"], list.C.Header.Tags.Select(t => t.Title));
        list.C.SetTagFilters(a, b);
        Assert.Equal(["都有"], list.Titles);
        Assert.Equal([a, b], list.C.Header.SelectedTags);
        list.C.SetTagFilters();
        Assert.Equal(["都有", "只有甲"], list.Titles);
    }

    [Fact]
    public void TrashedAndCompletedMembersStillShow()
    {
        string a = store.Create("甲", V.Inbox), b = store.Create("乙", V.Inbox);
        store.SetStatus([b], ItemStatus.Completed);
        store.Delete([a]);
        Assert.Equal(["甲", "乙"], Open(a, b).Titles);
    }

    [Fact]
    public void RenamingATagRefreshesTheBarWithoutAnExplicitReload()
    {
        var a = store.Create("甲项", V.Inbox);
        var tag = store.CreateTag("甲", [a]);
        var list = Open(a);
        Assert.Equal(["甲"], list.C.Header.Tags.Select(t => t.Title));
        store.RenameTag(tag, "乙");
        Assert.Equal(["乙"], list.C.Header.Tags.Select(t => t.Title));
    }

    [Fact]
    public void CreatingInTheSpecialListIsRefused()
    {
        foreach (var create in new Action[] { () => store.Create("新的", Items("a")), () => store.CreateNote("新的", "", Items("a"), null) })
            Assert.Contains("cannot create in", Assert.Throws<StoreError>(create).Message);
        // 控制器不让开这张卡片。
        var list = Open(store.Create("甲", V.Inbox));
        list.C.CreateTask();
        Assert.Null(list.Model.ExpandedId);
    }

    [Fact]
    public void ALinkWithSeveralIdsOpensTheSpecialListAndOneIdStillReveals()
    {
        string a = store.Create("甲", V.Inbox), b = store.Create("乙", V.Anytime);
        Assert.Equal(new UrlOutcome.ShowView(Items(a, b)), store.OpenUrl($"errand://show?ids={a},{b}"));
        Assert.Equal(new UrlOutcome.ShowItem(a), store.OpenUrl($"errand://show?id={a}"));
    }
}
