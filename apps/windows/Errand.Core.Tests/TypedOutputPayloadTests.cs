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
