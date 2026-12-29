// N58 Stage 3b：payload 输出枚举的完整性守卫。记录类层次编译器判不了穷尽，
// 所以用反射核对下面的表覆盖了绑定里的**每一个**变体（仿 N57 的 EveryPayloadVariantIsInTheRoundTripTable），
// 再核对每个变体投影回类型化前的扁平写法。

using System.Reflection;
using Errand.Core;

namespace Errand.Core.Tests;

public class TypedOutputPayloadTests
{
    private static readonly (FfiUrlOutcome Value, string Kind, string? Id, string? View)[] UrlOutcomes =
    [
        (new FfiUrlOutcome.Created("i1"), "created", "i1", null),
        (new FfiUrlOutcome.ShowItem("i2"), "show_item", "i2", null),
        (new FfiUrlOutcome.ShowView("today"), "show_view", null, "today"),
        (new FfiUrlOutcome.Changed("i3"), "changed", "i3", null),
        (new FfiUrlOutcome.Windows(), "windows", null, null),
        (new FfiUrlOutcome.Text(), "text", null, null),
    ];

    private static void Covered<T>(IEnumerable<T> table)
    {
        var covered = table.Select(v => v!.GetType()).ToHashSet();
        foreach (var variant in typeof(T).GetNestedTypes(BindingFlags.Public))
            Assert.Contains(variant, covered);
    }

    [Fact]
    public void EveryUrlOutcomeVariantIsInTheFlatTable()
    {
        Covered(UrlOutcomes.Select(x => x.Value));
        foreach (var (value, kind, id, view) in UrlOutcomes)
            Assert.Equal((kind, id, view), TypedOutputs.Flat(value));
    }

    /// 分组的 15 个变体（＋容器组的两种容器）都在扁平表里，七个字段逐条相同。
    private static readonly (FfiSectionKind Value, TypedOutputs.FlatSection Flat)[] SectionKinds =
    [
        (new FfiSectionKind.Plain(), new("plain", null, null, null, null, null, false)),
        (new FfiSectionKind.Evening(), new("evening", null, null, null, null, null, false)),
        (new FfiSectionKind.Day("2026-12-25"), new("day", "2026-12-25", null, null, null, null, false)),
        (new FfiSectionKind.Month("2027-02-01"), new("month", "2027-02-01", null, null, null, null, false)),
        (new FfiSectionKind.ClosedOn("2026-12-18"), new("closed_on", "2026-12-18", null, null, null, null, false)),
        (new FfiSectionKind.Heading("h", "第一步"), new("heading", null, "h", "第一步", null, null, false)),
        (new FfiSectionKind.Paused(), new("paused", null, null, null, null, null, false)),
        (new FfiSectionKind.Later(null), new("later", null, null, null, null, null, false)),
        (new FfiSectionKind.Later("a"), new("later", null, null, null, "a", null, false)),
        (new FfiSectionKind.Logged(), new("logged", null, null, null, null, null, false)),
        (new FfiSectionKind.ActiveProjects(), new("active_projects", null, null, null, null, null, false)),
        (new FfiSectionKind.Upcoming(), new("upcoming", null, null, null, null, null, false)),
        (new FfiSectionKind.Someday(), new("someday", null, null, null, null, null, false)),
        (new FfiSectionKind.Overdue(), new("overdue", null, null, null, null, null, false)),
        (new FfiSectionKind.Year("2028-01-01"), new("year", "2028-01-01", null, null, null, null, false)),
        (new FfiSectionKind.Container(FfiContainerKind.Area, "a", "生活", false),
            new("area", null, null, null, "a", "生活", false)),
        (new FfiSectionKind.Container(FfiContainerKind.Project, "p", "装修", true),
            new("project", null, null, null, "p", "装修", true)),
    ];

    [Fact]
    public void EverySectionKindVariantIsInTheFlatTable()
    {
        Covered(SectionKinds.Select(x => x.Value));
        foreach (var (value, flat) in SectionKinds)
            Assert.Equal(flat, TypedOutputs.Flat(value));
    }

    [Fact]
    public void EveryContainerKindVariantIsInTheSpellingTable()
    {
        Assert.Equal("area", TypedOutputs.Spelling(FfiContainerKind.Area));
        Assert.Equal("project", TypedOutputs.Spelling(FfiContainerKind.Project));
        Assert.Equal(2, Enum.GetValues<FfiContainerKind>().Length);
    }

    /// 六个变体在真实调用里各自出现一次（ID / 视图键跟着变体走）。
    [Fact]
    public void UrlOutcomesCarryTheirPayload()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        core.SetExternalAddAllowed(true);
        var created = Assert.IsType<FfiUrlOutcome.Created>(core.OpenUrl("errand://add?title=x"));
        Assert.Equal(("created", created.Id, null), TypedOutputs.Flat(created));
        Assert.Equal(new FfiUrlOutcome.ShowItem(created.Id), core.OpenUrl($"errand://show?id={created.Id}"));
        Assert.Equal(new FfiUrlOutcome.ShowView("upcoming"), core.OpenUrl("errand://show?view=upcoming"));
        var area = core.Execute(new FfiCommand.CreateArea("生活"), []).CreatedId!;
        Assert.Equal(new FfiUrlOutcome.Changed(area), core.OpenUrl($"errand://rename-area?area={area}&title=z"));
        Assert.Equal(new FfiUrlOutcome.Windows(), core.OpenUrl("errand://windows"));
        // `copy` 只答命令行：这里照旧拒绝（行为没变）。
        Assert.Equal("invalid_argument",
            Assert.Throws<FfiException.Failed>(() => core.OpenUrl($"errand://copy?as=text&id={created.Id}")).code);
    }
}
