// N57 Stage 2：映射层的完整性守卫。
// - C-style 枚举（DayStep / ItemStatus / Remaining / RepeatMode）：`Spelling` 的 switch 没有 default，
//   核心加一个变体就触发 CS8509，本项目把它当错误（见 csproj），编译直接过不去。
// - payload 枚举（记录类层次，编译器无法判定穷尽）：`Spelling` 的兜底分支报出变体名，
//   而 `EveryPayloadVariantIsInTheRoundTripTable` 用反射核对下面的表覆盖了每一个变体——
//   核心加一个变体而表里漏了，这条测试红。
// 往返测试再证明 TypedInputs 认得每一个变体的契约写法：两个方向都堵住，映射不会漏值。

using System.Reflection;
using Errand.Core;

namespace Errand.Core.Tests;

public class TypedInputMappingTests
{
    private static readonly FfiCreateTarget[] CreateTargets =
    [
        new FfiCreateTarget.Inbox(), new FfiCreateTarget.Today(), new FfiCreateTarget.Evening(),
        new FfiCreateTarget.Upcoming(), new FfiCreateTarget.Anytime(), new FfiCreateTarget.Someday(),
        new FfiCreateTarget.On("2026-12-25"), new FfiCreateTarget.Area("a"),
        new FfiCreateTarget.Project("p"), new FfiCreateTarget.Heading("h"),
    ];

    private static readonly FfiListTarget[] ListTargets =
    [
        new FfiListTarget.Inbox(), new FfiListTarget.NoList(), new FfiListTarget.Area("a"),
        new FfiListTarget.Project("p"), new FfiListTarget.Heading("h"),
    ];

    private static readonly FfiOrderList[] OrderLists =
    [
        new FfiOrderList.Today(), new FfiOrderList.Evening(), new FfiOrderList.Inbox(),
        new FfiOrderList.Anytime(), new FfiOrderList.Someday(), new FfiOrderList.Area("a"),
        new FfiOrderList.Project("p"), new FfiOrderList.Heading("h"), new FfiOrderList.On("2026-12-25"),
        new FfiOrderList.AnytimeGroup(null), new FfiOrderList.AnytimeGroup("area:a"),
        new FfiOrderList.AnytimeGroup("project:p"), new FfiOrderList.SomedayGroup(null),
        new FfiOrderList.SomedayGroup("area:a"), new FfiOrderList.SomedayGroup("project:p"),
    ];

    private static readonly FfiWhenInput[] WhenInputs =
    [
        new FfiWhenInput.Today(), new FfiWhenInput.Evening(),
        new FfiWhenInput.Anytime(), new FfiWhenInput.Someday(), new FfiWhenInput.On("2026-12-25"),
    ];

    private static string Unmapped(object v) =>
        throw new Xunit.Sdk.XunitException($"unmapped variant {v.GetType().Name}");

    private static string Spelling(FfiCreateTarget t) => t switch
    {
        FfiCreateTarget.Inbox => "inbox",
        FfiCreateTarget.Today => "today",
        FfiCreateTarget.Evening => "evening",
        FfiCreateTarget.Upcoming => "upcoming",
        FfiCreateTarget.Anytime => "anytime",
        FfiCreateTarget.Someday => "someday",
        FfiCreateTarget.On v => $"day:{v.Date}",
        FfiCreateTarget.Area v => $"area:{v.Id}",
        FfiCreateTarget.Project v => $"project:{v.Id}",
        FfiCreateTarget.Heading v => $"heading:{v.Id}",
        _ => Unmapped(t),
    };

    private static string Spelling(FfiListTarget t) => t switch
    {
        FfiListTarget.Inbox => "inbox",
        FfiListTarget.NoList => "no_list",
        FfiListTarget.Area v => $"area:{v.Id}",
        FfiListTarget.Project v => $"project:{v.Id}",
        FfiListTarget.Heading v => $"heading:{v.Id}",
        _ => Unmapped(t),
    };

    private static string Spelling(FfiOrderList t) => t switch
    {
        FfiOrderList.Today => "today",
        FfiOrderList.Evening => "evening",
        FfiOrderList.Inbox => "inbox",
        FfiOrderList.Anytime => "anytime",
        FfiOrderList.Someday => "someday",
        FfiOrderList.Area v => $"area:{v.Id}",
        FfiOrderList.Project v => $"project:{v.Id}",
        FfiOrderList.Heading v => $"heading:{v.Id}",
        FfiOrderList.On v => $"day:{v.Date}",
        FfiOrderList.AnytimeGroup v => $"anytime:{v.Group ?? "none"}",
        FfiOrderList.SomedayGroup v => $"someday:{v.Group ?? "none"}",
        _ => Unmapped(t),
    };

    private static string Spelling(FfiWhenInput t) => t switch
    {
        FfiWhenInput.Today => "today",
        FfiWhenInput.Evening => "evening",
        FfiWhenInput.Anytime => "anytime",
        FfiWhenInput.Someday => "someday",
        FfiWhenInput.On => "on",
        _ => Unmapped(t),
    };

    private static string Spelling(FfiDayStep t) => t switch
    {
        FfiDayStep.NextDay => "next_day",
        FfiDayStep.PrevDay => "prev_day",
        FfiDayStep.NextWeek => "next_week",
        FfiDayStep.PrevWeek => "prev_week",
    };

    private static string Spelling(FfiItemStatus t) => t switch
    {
        FfiItemStatus.Open => "open",
        FfiItemStatus.Completed => "completed",
        FfiItemStatus.Canceled => "canceled",
    };

    private static string Spelling(FfiRemaining t) => t switch
    {
        FfiRemaining.CompleteAll => "complete_all",
        FfiRemaining.CancelAll => "cancel_all",
    };

    private static string Spelling(FfiRepeatMode t) => t switch
    {
        FfiRepeatMode.Schedule => "schedule",
        FfiRepeatMode.AfterCompletion => "after_completion",
    };

    private static string Spelling(FfiSearchScope t) => t switch
    {
        FfiSearchScope.QuickFind => "quick_find",
        FfiSearchScope.Full => "full",
    };

    private static string Spelling(FfiLogMode t) => t switch
    {
        FfiLogMode.Immediate => "immediate",
        FfiLogMode.NextDay => "next_day",
        FfiLogMode.Manual => "manual",
    };

    private static string Spelling(FfiSystemEvent t) => t switch
    {
        FfiSystemEvent.Launch => "launch",
        FfiSystemEvent.Tick => "tick",
        FfiSystemEvent.Wake => "wake",
        FfiSystemEvent.TimeZoneChanged => "time_zone_changed",
    };

    private static string Spelling(FfiCandidateMode t) => t switch
    {
        FfiCandidateMode.When => "when",
        FfiCandidateMode.Deadline => "deadline",
    };

    private static string Spelling(FfiPasteTarget t) => t switch
    {
        FfiPasteTarget.Checklist => "checklist",
        FfiPasteTarget.Notes => "notes",
    };

    [Fact]
    public void EveryCreateTargetVariantRoundTripsThroughTheFixtureSpelling()
    {
        foreach (var v in CreateTargets) Assert.Equal(v, TypedInputs.CreateTarget(Spelling(v)));
    }

    [Fact]
    public void EveryListTargetVariantRoundTrips()
    {
        foreach (var v in ListTargets) Assert.Equal(v, TypedInputs.ListTarget(Spelling(v)));
    }

    [Fact]
    public void EveryOrderListVariantRoundTrips()
    {
        foreach (var v in OrderLists) Assert.Equal(v, TypedInputs.OrderList(Spelling(v)));
    }

    [Fact]
    public void EveryWhenInputVariantRoundTripsAndOnAlwaysCarriesItsDate()
    {
        foreach (var v in WhenInputs)
            Assert.Equal(v, TypedInputs.WhenInput(Spelling(v), (v as FfiWhenInput.On)?.Date));
        // 「on 没有日期」这个非法态在类型里写不出来，映射层也不接受。
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.WhenInput("on", null));
    }

    [Fact]
    public void EverySimpleEnumVariantRoundTrips()
    {
        foreach (var v in Enum.GetValues<FfiDayStep>()) Assert.Equal(v, TypedInputs.DayStep(Spelling(v)));
        foreach (var v in Enum.GetValues<FfiItemStatus>()) Assert.Equal(v, TypedInputs.ItemStatus(Spelling(v)));
        foreach (var v in Enum.GetValues<FfiRemaining>()) Assert.Equal(v, TypedInputs.Remaining(Spelling(v)));
        foreach (var v in Enum.GetValues<FfiRepeatMode>()) Assert.Equal(v, TypedInputs.RepeatMode(Spelling(v)));
        foreach (var v in Enum.GetValues<FfiSearchScope>()) Assert.Equal(v, TypedInputs.SearchScope(Spelling(v)));
        foreach (var v in Enum.GetValues<FfiLogMode>()) Assert.Equal(v, TypedInputs.LogMode(Spelling(v)));
        foreach (var v in Enum.GetValues<FfiSystemEvent>()) Assert.Equal(v, TypedInputs.SystemEvent(Spelling(v)));
        foreach (var v in Enum.GetValues<FfiCandidateMode>()) Assert.Equal(v, TypedInputs.CandidateMode(Spelling(v)));
        foreach (var v in Enum.GetValues<FfiPasteTarget>()) Assert.Equal(v, TypedInputs.PasteTarget(Spelling(v)));
        Assert.Null(TypedInputs.Remaining(null));
    }

    /// 核心加一个 payload 变体而上面的表漏了，这里红（记录类层次编译器判不了穷尽，用反射兜住）。
    [Fact]
    public void EveryPayloadVariantIsInTheRoundTripTable()
    {
        Covered(CreateTargets);
        Covered(ListTargets);
        Covered(OrderLists);
        Covered(WhenInputs);
    }

    private static void Covered<T>(IEnumerable<T> table)
    {
        var covered = table.Select(v => v!.GetType()).ToHashSet();
        foreach (var variant in typeof(T).GetNestedTypes(BindingFlags.Public))
            Assert.Contains(variant, covered);
    }

    /// 认不出的写法一律抛，不落到某个默认值上。
    [Fact]
    public void UnknownSpellingsThrowInsteadOfFallingBack()
    {
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.CreateTarget("mars"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.ListTarget("mars"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.OrderList("mars"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.DayStep("sideways"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.ItemStatus("done"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.Remaining("maybe"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.RepeatMode("hourly"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.WhenInput("someday-ish", null));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.SearchScope("web"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.LogMode("never"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.SystemEvent("reboot"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.CandidateMode("later"));
        Assert.Throws<Xunit.Sdk.XunitException>(() => TypedInputs.PasteTarget("elsewhere"));
    }
}
