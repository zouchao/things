using Errand.App.CoreStore;
using Errand.App.Store;
using Errand.Core;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// N60：三个编码点（查询的键、列表页的键、随时／某天排序的组）映射到核心的哪一种。
/// 把映射出来的写回字符串（拼写在这里独立写一遍，不复用适配器），与 `ViewID.ToString()` 逐个对照。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/ViewKeyEncodingTests.swift。
public class ViewKeyEncodingTests
{
    private static readonly LocalDay D = new(2026, 12, 18);

    private static string Spelling(FfiListKey key) => key switch
    {
        FfiListKey.Area(var id) => $"area:{id}",
        FfiListKey.Project(var id) => $"project:{id}",
        FfiListKey.Heading(var id) => $"heading:{id}",
        _ => "?",
    };

    private static string Spelling(FfiViewKey key) => key switch
    {
        FfiViewKey.System(var view) => view.ToString().ToLowerInvariant(),
        FfiViewKey.List(var list) => Spelling(list),
        _ => "?",
    };

    private static string Spelling(FfiPageKey key) => key switch
    {
        FfiPageKey.View(var view) => Spelling(view),
        FfiPageKey.Tag(var id) => $"tag:{id}",
        FfiPageKey.Deadlines => "deadlines",
        FfiPageKey.Tomorrow => "tomorrow",
        FfiPageKey.On(var date) => $"day:{date}",
        FfiPageKey.Notes => "notes",
        FfiPageKey.LoggedProjects => "logged_projects",
        FfiPageKey.Items(var ids) => $"items:{string.Join(",", ids)}",
        _ => "?",
    };

    /// 查询里会走到核心 `View` 的十个。
    private static readonly ViewID[] ViewKeys = [.. ViewID.System, V.Project("p1"), V.Area("a1"), V.Heading("h1")];

    [Fact]
    public void ViewKeySpellsExactlyWhatTheCoreUsedToParse() =>
        Assert.All(ViewKeys, view => Assert.Equal(view.ToString(), Spelling(CoreTaskStore.ViewKey(view))));

    [Fact]
    public void ViewKeyRejectsTheViewsThatNeverReachIt() => Assert.All(
        [
            new ViewID.Tag("t1"), V.Repeating, V.Deadlines, V.AllProjects, V.LoggedProjects, V.Tomorrow, V.Day(D), V.Notes, new ViewID.Items(["i1"]),
            V.Jira, V.Teams, V.Calendar,
        ],
        view => AssertFails("invalid_argument", () => CoreTaskStore.ViewKey(view)));

    [Fact]
    public void PageKeySpellsExactlyWhatTheCoreUsedToParse() => Assert.All(
        [
            .. ViewKeys, new ViewID.Tag("t1"), V.Deadlines, V.Tomorrow, V.Day(D), V.Notes, V.LoggedProjects,
            new ViewID.Items(["i1", "i2"]), new ViewID.Items([]), new ViewID.Items(["only"]),
        ],
        view => Assert.Equal(view.ToString(), Spelling(CoreTaskStore.PageKey(view))));

    /// 「明天」仍是核心的 Tomorrow（随日子走），不是固定的一天。
    [Fact]
    public void TomorrowStaysTheCoresTomorrowRatherThanAFixedDay()
    {
        Assert.Equal("tomorrow", Spelling(CoreTaskStore.PageKey(V.Tomorrow)));
        Assert.Equal("day:2026-12-18", Spelling(CoreTaskStore.PageKey(V.Day(D))));
    }

    [Fact]
    public void PageKeyRejectsRepeatingAllProjectsAndJira() => Assert.All(
        [V.Repeating, V.AllProjects, V.Jira, V.Teams, V.Calendar],
        view => AssertFails("invalid_argument", () => CoreTaskStore.PageKey(view)));

    [Fact]
    public void OrderGroupSpellsTheContainerKey()
    {
        Assert.Equal("area:a1", Spelling(CoreTaskStore.OrderGroup(ContainerKind.Area, "a1")));
        Assert.Equal("project:p1", Spelling(CoreTaskStore.OrderGroup(ContainerKind.Project, "p1")));
    }

    /// 新建目标和排序列表：同样的写法对照。能新建、能排序的列表正好是映射得出来的那些。
    [Fact]
    public void CreateTargetAndOrderListCoverExactlyTheListsThatAllowIt()
    {
        using var store = InMemory(D);
        static string Name(object target) => target.GetType().Name.ToLowerInvariant() + target switch
        {
            FfiCreateTarget.Area(var id) => $":{id}",
            FfiCreateTarget.Project(var id) => $":{id}",
            FfiCreateTarget.Heading(var id) => $":{id}",
            FfiCreateTarget.On(var date) => $":{date}",
            FfiOrderList.Area(var id) => $":{id}",
            FfiOrderList.Project(var id) => $":{id}",
            FfiOrderList.Heading(var id) => $":{id}",
            FfiOrderList.On(var date) => $":{date}",
            _ => "",
        };
        foreach (var view in StoreValueTests.AllKeys.Select(key => ViewID.Parse(key)!))
        {
            var expected = view switch
            {
                ViewID.Tomorrow => "on:2026-12-19",
                ViewID.Day(var date) => $"on:{date}",
                _ => view.ToString(),
            };
            if (view.AllowsCreate) Assert.Equal(expected, Name(store.CreateTarget(view)));
            else AssertFails("invalid_argument", () => store.CreateTarget(view));
            if (view.AllowsManualOrder) Assert.Equal(expected, Name(store.OrderList(view)));
            else AssertFails("invalid_argument", () => store.OrderList(view));
        }
    }
}

/// 核心的每一种值都映射得出来，而且名字对得上。带参数的类型 C# 编译器查不出漏了哪一种，由这里用反射列全。
public class CoreMappingTests
{
    private static readonly LocalDay D = new(2026, 12, 18);

    /// 绑定里 `T` 的每一种，参数填占位值。
    private static IEnumerable<T> Variants<T>() => typeof(T).GetNestedTypes().Where(t => t.IsSubclassOf(typeof(T))).Select(type =>
    {
        var constructor = type.GetConstructors().MaxBy(c => c.GetParameters().Length)!;
        return (T)constructor.Invoke([.. constructor.GetParameters().Select(p =>
            p.ParameterType == typeof(string) ? p.Name == "View" ? "today" : "2026-12-20" : Activator.CreateInstance(p.ParameterType))]);
    });

    private static void SameNames<TCore>(Func<TCore, object?> map) => Assert.All(Variants<TCore>(), value =>
        Assert.Equal(value!.GetType().Name, map(value)?.GetType().Name));

    [Fact]
    public void EverySectionKindMaps()
    {
        SameNames<FfiSectionKind>(CoreTaskStore.SectionKind);
        Assert.Equal(new TaskSectionKind.EveningGroup(ContainerKind.Project, "p", "P"),
            CoreTaskStore.SectionKind(new FfiSectionKind.Container(FfiContainerKind.Project, "p", "P", true)));
        Assert.Equal(new TaskSectionKind.Container(ContainerKind.Area, "a", "A"),
            CoreTaskStore.SectionKind(new FfiSectionKind.Container(FfiContainerKind.Area, "a", "A", false)));
        Assert.Equal(new TaskSectionKind.Year(new LocalDay(2027, 1, 1)), CoreTaskStore.SectionKind(new FfiSectionKind.Year("2027-01-01")));
        Assert.Equal(Plain, CoreTaskStore.SectionKind(new FfiSectionKind.Day("soon"))); // 认不出的日子
    }

    [Fact]
    public void EveryListKeyAndCandidateLabelMaps()
    {
        SameNames<FfiListKey>(CoreTaskStore.ListView);
        SameNames<FfiCandidateLabel>(CoreTaskStore.Label);
        Assert.Equal(new CandidateLabel.Offset(10, "week"), CoreTaskStore.Label(new FfiCandidateLabel.Offset(10, FfiOffsetUnit.Week)));
    }

    [Fact]
    public void EveryParsedWhenMaps()
    {
        Assert.All(Variants<FfiParsedWhen>(), when => Assert.NotNull(CoreTaskStore.ParsedWhen(when, D)));
        Assert.Equal(On(D, evening: true), CoreTaskStore.ParsedWhen(new FfiParsedWhen.Evening(), D));
        Assert.Equal(On(D.AddingDays(2)), CoreTaskStore.ParsedWhen(new FfiParsedWhen.On("2026-12-20"), D));
        Assert.Null(CoreTaskStore.ParsedWhen(new FfiParsedWhen.On("soon"), D));
    }

    [Fact]
    public void UrlOutcomesTheUiHasNothingToDoForAreDropped()
    {
        Assert.Equal(
            ["Created", "ShowItem", "ShowView"],
            Variants<FfiUrlOutcome>().Select(CoreTaskStore.Outcome).OfType<UrlOutcome>().Select(o => o.GetType().Name));
        Assert.Null(CoreTaskStore.Outcome(new FfiUrlOutcome.ShowView("nowhere")));
    }

    [Fact]
    public void EnumsMapByName()
    {
        static void Same<TFrom, TTo>(Func<TFrom, TTo> map) where TFrom : struct, Enum where TTo : notnull => Assert.All(
            Enum.GetValues<TFrom>(), value => Assert.Equal(value.ToString(), map(value).ToString()!.Split(' ')[0]));
        static string Lower(Enum value) => value.ToString().ToLowerInvariant();
        Same<FfiItemStatus, ItemStatus>(CoreTaskStore.Status);
        Same<ItemStatus, FfiItemStatus>(CoreTaskStore.StatusInput);
        Same<FfiRepeatState, RepeatState>(CoreTaskStore.RepeatStateOutput);
        Same<FfiRepeatMode, RepeatMode>(CoreTaskStore.RepeatModeOutput);
        Same<RepeatMode, FfiRepeatMode>(CoreTaskStore.RepeatModeInput);
        Same<FfiLogMode, LogMode>(CoreTaskStore.LogModeOutput);
        Same<LogMode, FfiLogMode>(CoreTaskStore.LogModeInput);
        Same<FfiSnapshotKind, SnapshotKind>(CoreTaskStore.SnapshotKindOutput);
        Same<FfiContainerKind, ContainerKind>(CoreTaskStore.Container);
        Same<RemainingChoice, FfiRemaining>(CoreTaskStore.RemainingInput);
        Same<SystemEvent, FfiSystemEvent>(CoreTaskStore.SystemEventInput);
        Same<PasteTarget, FfiPasteTarget>(CoreTaskStore.PasteTargetInput);
        Same<FindKind, FfiFindKind>(CoreTaskStore.FindKindInput);
        Same<FindStart, FfiFindStart>(CoreTaskStore.FindStartInput);
        Same<FindSort, FfiFindSort>(CoreTaskStore.FindSortInput);
        Assert.All(Enum.GetValues<FfiView>(), v => Assert.Equal(Lower(v), CoreTaskStore.SystemView(v).ToString()));
        Assert.All(Enum.GetValues<FfiSearchHitKind>(), k => Assert.Equal(Lower(k), CoreTaskStore.SearchKind(k)));
        Assert.All(Enum.GetValues<FfiOffsetUnit>(), u => Assert.Equal(Lower(u), CoreTaskStore.OffsetUnit(u)));
        Assert.Equal([V.Repeating, V.Tomorrow, V.AllProjects], Enum.GetValues<FfiDerivedView>().Select(CoreTaskStore.DerivedView));
    }
}
