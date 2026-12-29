using Errand.Core;

namespace Errand.Core.Tests;

/// 结构化错误（错误码、可否重试）原样到达 C#，界面层按错误码选文案。
public class ErrorTests
{
    [Fact]
    public void NotFoundArrivesWithCodeAndNotRetryable()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var err = Assert.Throws<FfiException.Failed>(() => core.Complete(["missing"]));
        Assert.Equal("not_found", err.code);
        Assert.False(err.retryable);
        Assert.False(string.IsNullOrEmpty(err.message));
    }

    /// N60：`Query` 收 `FfiView`，`"no-such-view"` 在类型里写不出来（七个变体见 TypedInputMappingTests）。
    /// 仍然可表示的 invalid_argument：空容器 ID 的视图键。
    [Fact]
    public void AnEmptyContainerIdIsInvalidArgument()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var err = Assert.Throws<FfiException.Failed>(
            () => core.View(new FfiViewKey.List(new FfiListKey.Project(""))));
        Assert.Equal("invalid_argument", err.code);
        Assert.False(err.retryable);
    }

    [Fact]
    public void FailedCommandKeepsCoreUsable()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var id = core.CreateTodo("买猫粮");
        Assert.Throws<FfiException.Failed>(() => core.Complete([id, "missing"]));
        // 整条命令回滚：存在的那个也没被完成
        Assert.Equal(FfiStatus.Open, core.Query(FfiView.Inbox).Single().Status);
    }
}
