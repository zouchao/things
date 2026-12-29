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

    /// C-style 枚举：表覆盖每一个变体，拼写逐条相同且不重复。
    private static void Covers<T>(IEnumerable<(T Value, string Spelling)> table, Func<T, string> spelling)
        where T : struct, Enum
    {
        var values = Enum.GetValues<T>();
        var listed = table.ToArray();
        Assert.Equal(values.Length, listed.Length);
        foreach (var v in values) Assert.Contains(v, listed.Select(x => x.Value));
        foreach (var (v, sp) in listed) Assert.Equal(sp, spelling(v));
        Assert.Equal(listed.Length, listed.Select(x => x.Spelling).Distinct().Count());
    }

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

    private static readonly (FfiParsedWhen Value, string When, string? Day)[] ParsedWhens =
    [
        (new FfiParsedWhen.On("2026-12-25"), "on", "2026-12-25"),
        (new FfiParsedWhen.Evening(), "evening", null),
        (new FfiParsedWhen.Someday(), "someday", null),
        (new FfiParsedWhen.Anytime(), "anytime", null),
    ];

    private static readonly (FfiCandidateLabel Value, string Label, long? Count, string? Unit)[] CandidateLabels =
    [
        (new FfiCandidateLabel.Today(), "today", null, null),
        (new FfiCandidateLabel.Tomorrow(), "tomorrow", null, null),
        (new FfiCandidateLabel.Evening(), "evening", null, null),
        (new FfiCandidateLabel.Someday(), "someday", null, null),
        (new FfiCandidateLabel.Anytime(), "anytime", null, null),
        (new FfiCandidateLabel.Date(), "date", null, null),
        (new FfiCandidateLabel.Offset(10, FfiOffsetUnit.Week), "offset", 10, "week"),
    ];

    [Fact]
    public void EveryParsedWhenVariantIsInTheFlatTable()
    {
        Covered(ParsedWhens.Select(x => x.Value));
        foreach (var (value, when, day) in ParsedWhens)
            Assert.Equal((when, day), TypedOutputs.Flat(value));
    }

    [Fact]
    public void EveryCandidateLabelVariantIsInTheFlatTable()
    {
        Covered(CandidateLabels.Select(x => x.Value));
        foreach (var (value, label, count, unit) in CandidateLabels)
            Assert.Equal((label, count, unit), TypedOutputs.Flat(value));
    }

    /// N59：容器列表的三个变体都在表里，键的拼写与类型化前逐字节相同。
    private static readonly (FfiListKey Value, string Key)[] ListKeys =
    [
        (new FfiListKey.Area("a1"), "area:a1"),
        (new FfiListKey.Project("p1"), "project:p1"),
        (new FfiListKey.Heading("h1"), "heading:h1"),
    ];

    [Fact]
    public void EveryListKeyVariantIsInTheKeyTable()
    {
        Covered(ListKeys.Select(x => x.Value));
        foreach (var (value, key) in ListKeys)
            Assert.Equal(key, TypedOutputs.Key(value));
    }

    [Fact]
    public void EveryOffsetUnitVariantIsInTheSpellingTable() => Covers(
        new[]
        {
            (FfiOffsetUnit.Day, "day"), (FfiOffsetUnit.Week, "week"),
            (FfiOffsetUnit.Month, "month"), (FfiOffsetUnit.Year, "year"),
        }, TypedOutputs.Spelling);

    /// 真实解析：预览的 When 带着日子，候选的「10 周后」带着数量和单位。
    [Fact]
    public void DateParseAndCandidatesCarryTheirPayload()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        Assert.Equal(new FfiParsedWhen.On("2026-12-19"), core.ParseDate("买牛奶 明天 下午3点", []).When);
        Assert.Equal(new FfiParsedWhen.Evening(), core.ParseDate("tonight", []).When);
        Assert.Null(core.ParseDate("2月30日交报告", []).When);
        var list = core.ParseDateCandidates("10w", FfiCandidateMode.When, false);
        Assert.Equal(new FfiParsedWhen.On("2027-02-26"), list[0].When);
        Assert.Equal(new FfiCandidateLabel.Offset(10, FfiOffsetUnit.Week), list[0].Label);
        Assert.Equal(new FfiCandidateLabel.Today(), core.ParseDateCandidates("today", FfiCandidateMode.When, false)[0].Label);
        Assert.Equal(new FfiCandidateLabel.Date(), core.ParseDateCandidates("2027-03-10", FfiCandidateMode.When, false)[0].Label);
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
