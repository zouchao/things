using Errand.App.Platform;
using Errand.App.Platform.Models;

namespace Errand.App.Tests.Platform;

/// 译自 QuickAddStateTests（含 QuickAddStateOpeningTests、QuickAddStateFieldsTests）。
public class QuickAddStateTests
{
    private static readonly LocalDay Friday = new(2026, 12, 25);
    private static readonly QuickAddEffect None = new QuickAddEffect.None(), Hide = new QuickAddEffect.Hide(), NeedsTitle = new QuickAddEffect.NeedsTitle();
    private static readonly QuickAddPhase Hidden = new QuickAddPhase.Hidden(), Editing = new QuickAddPhase.Editing();

    private static TimeSpan At(double seconds) => TimeSpan.FromSeconds(seconds);
    private static QuickAddEffect Show(QuickAddDraft draft) => new QuickAddEffect.Show(draft);
    private static QuickAddEffect Create(string title) => new QuickAddEffect.Create(new QuickAddDraft(title));

    private static QuickAddState EditingState()
    {
        var state = new QuickAddState();
        state.RequestShow(At(0));
        state.DidFocusInput(At(0.01));
        return state;
    }

    [Fact]
    public void ShowRequestFromHiddenOpensAndMeasuresUntilFocus()
    {
        var state = new QuickAddState();
        Assert.Equal(Show(new QuickAddDraft()), state.RequestShow(At(10)));
        Assert.Equal(new QuickAddPhase.Opening(At(10)), state.Phase);
        Assert.Equal(At(0.025), state.DidFocusInput(At(10.025)));
        Assert.Equal(Editing, state.Phase);
    }

    /// 开着时再按快捷键：保存这一条并关掉。空的直接关掉，只有字段没有标题时要标题。
    [Fact]
    public void ShowRequestWhileOpenSavesAndCloses()
    {
        var state = EditingState();
        state.Edit(title: "买猫粮");
        Assert.Equal(Create("买猫粮"), state.RequestShow(At(5)));
        Assert.Null(state.DidFocusInput(At(5.5))); // 不是一次新的显示，不能报耗时
        Assert.Equal(Hide, state.DidCreate());
        Assert.Equal(Hidden, state.Phase);

        state = EditingState();
        Assert.Equal(Hide, state.RequestShow(At(6)));
        Assert.Equal(Hidden, state.Phase);

        state = EditingState();
        state.SetDeadline(new LocalDay(2026, 12, 31));
        Assert.Equal(NeedsTitle, state.RequestShow(At(7)));
        Assert.Equal(Editing, state.Phase);
    }

    [Fact]
    public void ReturnWithTitleAsksToCreateTrimmedTitleThenHidesOnSuccess()
    {
        var state = EditingState();
        state.Edit(title: "  买猫粮 \n");
        Assert.Equal(Create("买猫粮"), state.Submit());
        Assert.Equal(new QuickAddPhase.Creating(), state.Phase);
        Assert.Equal(Hide, state.DidCreate());
        Assert.Equal(Hidden, state.Phase);
        Assert.Equal(new QuickAddDraft(), state.Draft);
    }

    [Fact]
    public void ReturnWithBlankTitleHidesWithoutCreating()
    {
        var state = EditingState();
        state.Edit(title: "   ");
        Assert.Equal(Hide, state.Submit());
        Assert.Equal(Hidden, state.Phase);
    }

    [Fact]
    public void FailedCreateKeepsPanelOpenWithError()
    {
        var state = EditingState();
        state.Edit(title: "买猫粮");
        state.Submit();
        Assert.Equal(new QuickAddEffect.ShowError("storage_full"), state.DidFailToCreate("storage_full"));
        Assert.Equal(Editing, state.Phase); // 输入要留着，好重试
        Assert.Equal("买猫粮", state.Draft.Title);
    }

    /// UX04：Esc 关掉并丢弃写的东西，不创建、不问；再次唤起是空的。
    [Fact]
    public void EscapeHidesAndDiscardsTheDraft()
    {
        var state = EditingState();
        state.Edit(title: "周五 交周报", notes: "带上数据");
        state.Revert("周五");
        Assert.Equal(Hide, state.Cancel());
        Assert.Equal(Hidden, state.Phase);
        Assert.False(state.HasDraft);
        Assert.Equal(new QuickAddDraft(), state.Draft);
        Assert.Equal(Show(new QuickAddDraft()), state.RequestShow(At(3)));
    }

    [Fact]
    public void EscapeAfterAFailedSaveDiscardsToo()
    {
        var state = EditingState();
        state.Edit(title: "买猫粮");
        state.Submit();
        state.DidFailToCreate("storage_full");
        Assert.Equal(Hide, state.Cancel());
        Assert.Equal(Show(new QuickAddDraft()), state.RequestShow(At(4)));
    }

    [Fact]
    public void AutofillAlwaysFillsTheNewPanel()
    {
        var state = EditingState();
        state.Edit(title: "旧的");
        state.Cancel();
        var prefill = new QuickAddDraft("Errand", "https://errand.app");
        Assert.Equal(Show(prefill), state.RequestShow(At(5), prefill));
    }

    [Fact]
    public void EditingTheTitleDropsRevertsThatNoLongerApply()
    {
        var state = EditingState();
        state.Edit(title: "tom call");
        state.Revert("tom");
        state.Revert("tom"); // C# 新增：重复撤回只记一次
        state.Edit(title: "Tom call mom"); // 不分大小写
        Assert.Equal(["tom"], state.Draft.Ignored);
        state.Edit(title: "call mom");
        Assert.Empty(state.Draft.Ignored);
    }

    [Fact]
    public void RepeatedReturnWhileCreatingIsIgnored()
    {
        var state = EditingState();
        state.Edit(title: "一");
        state.Submit();
        Assert.Equal(None, state.Submit()); // 第二个回车不能建出重复的
        // C# 新增：快捷键和 Esc 也一样，等核心返回
        Assert.Equal(None, state.RequestShow(At(1)));
        Assert.Equal(None, state.Cancel());
    }

    [Fact]
    public void EventsWhileHiddenAreIgnored()
    {
        var state = new QuickAddState();
        Assert.Equal(None, state.Submit());
        Assert.Equal(None, state.Cancel());
        Assert.Null(state.DidFocusInput(At(1)));
        Assert.Equal(None, state.DidCreate());
        Assert.Equal(None, state.DidFailToCreate("late"));
    }

    // 面板没成为前台窗口时状态停在 Opening：不该挡住已经打了字的回车。

    [Fact]
    public void ReturnWhileStillOpeningSavesTheTypedText()
    {
        var state = new QuickAddState();
        state.RequestShow(At(0));
        state.Edit(title: "买牛奶");
        Assert.Equal(Create("买牛奶"), state.Submit());
        Assert.Equal(Hide, state.DidCreate());
    }

    [Fact]
    public void TheHotKeyAgainWhileStillOpeningSavesTheTypedText()
    {
        var state = new QuickAddState();
        state.RequestShow(At(0));
        state.Edit(title: "买牛奶");
        Assert.Equal(Create("买牛奶"), state.RequestShow(At(1)));
        Assert.Equal(Hide, state.DidCreate());
    }

    [Fact]
    public void ReturnOnAnEmptyPanelThatIsStillOpeningJustHides()
    {
        var state = new QuickAddState();
        state.RequestShow(At(0));
        Assert.Equal(Hide, state.Submit());
        Assert.Equal(Hidden, state.Phase);
    }

    // When、标签、清单和截止日

    [Fact]
    public void EscapeDiscardsTheFieldsToo()
    {
        var state = EditingState();
        state.SetWhen(new When.On(Friday, Evening: false), "20:00");
        state.SetDeadline(new LocalDay(2026, 12, 31));
        state.SetTags([new QuickAddTag("t1", "跑腿"), new QuickAddTag(null, "节日")]);
        state.SetChecklist(["选卡片", "包装"]);
        Assert.True(state.HasDraft); // 只有字段也算草稿
        Assert.Equal(Hide, state.Cancel());
        Assert.Equal(Show(new QuickAddDraft()), state.RequestShow(At(1)));
    }

    [Fact]
    public void SubmitHandsEveryFieldToCreateAndClearsAfterwards()
    {
        var state = EditingState();
        state.Edit(title: " 买礼物 ", notes: " 给小李\n");
        state.SetWhen(new When.On(Friday, Evening: true), "20:00");
        state.SetDeadline(Friday);
        state.SetTags([new QuickAddTag("t1", "跑腿")]);
        state.SetChecklist(["选卡片", " "]);
        Assert.Equal(new QuickAddEffect.Create(new QuickAddDraft("买礼物", "给小李")
        {
            When = new When.On(Friday, Evening: true),
            Reminder = "20:00",
            Deadline = Friday,
            Tags = [new QuickAddTag("t1", "跑腿")],
            Checklist = ["选卡片"], // 空白的清单项丢掉
        }), state.Submit());
        Assert.Equal(Hide, state.DidCreate());
        Assert.False(state.HasDraft);
    }

    [Fact]
    public void FieldsWithoutATitleDoNotCreate()
    {
        var state = EditingState();
        state.SetDeadline(Friday);
        Assert.Equal(NeedsTitle, state.Submit());
        Assert.Equal(Editing, state.Phase);
        Assert.True(state.HasDraft);
    }

    /// C# 新增：清掉 When 连提醒一起清；每个字段单独设都算草稿，空白的清单项不算。
    [Fact]
    public void EachFieldAloneIsADraftAndClearingWhenDropsItsReminder()
    {
        void Check(Action<QuickAddState> set, bool isDraft)
        {
            var state = EditingState();
            set(state);
            Assert.Equal(isDraft, state.HasDraft);
        }
        Check(s => s.Edit(notes: "备注"), true);
        Check(s => s.SetWhen(new When.Someday(), null), true);
        Check(s => s.SetTags([new QuickAddTag(null, "节日")]), true);
        Check(s => s.SetChecklist(["a"]), true);
        Check(s => s.SetChecklist([" "]), false);

        var state = EditingState();
        state.SetWhen(new When.Anytime(), "20:00");
        Assert.Equal("20:00", state.Draft.Reminder);
        state.SetWhen(null, "20:00");
        Assert.Null(state.Draft.Reminder);
        Assert.False(state.HasDraft);
    }
}
