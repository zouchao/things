// 重复任务和项目的值类型（requirements §2.4、design.md §4.3），与核心导出的一一对应，CoreTaskStore 只做类型转换。
// 移植自 apps/macos/Sources/ErrandStore/Repeat.swift。
namespace Errand.App.Store;

/// 行的重复身份（ui-design.md §5.1）：模板和预测行标题前蓝色圆底箭头，副本小灰箭头（N13）。
public closed record RepeatBadge
{
    /// 模板：不计为普通待办；勾选它等于完成最近一期。
    public sealed record Template(string RuleId) : RepeatBadge;
    /// 已生成的副本；`Date` 是期次键，改期不变。
    public sealed record Copy(string SourceId, LocalDay Date) : RepeatBadge;
    /// 计划视图里尚未生成的期次；行 ID 是 `模板ID@期次`，只用于界面定位。
    public sealed record Forecast(string SourceId, LocalDay Date) : RepeatBadge;

    public bool IsForecast => this is Forecast;
    public bool IsCopy => this is Copy;
    public bool IsTemplate => this is Template;

    /// 副本和预测行跳转、作用于的模板；模板本身返回 null（它的 ID 就是行 ID）。
    public string? TemplateId => this switch
    {
        Template => null,
        Copy(var id, _) => id,
        Forecast(var id, _) => id,
    };

    public LocalDay? Occurrence => this switch
    {
        Template => null,
        Copy(_, var date) => date,
        Forecast(_, var date) => date,
    };
}

/// 改到哪一天（N27）：日期命令的三种写法。
public closed record RedateTarget
{
    public sealed record When(Store.When Value) : RedateTarget;
    /// ±1 天、±1 周。
    public sealed record Step(int Days) : RedateTarget;
    /// Jump Start 输入框的文字，可以带时间。
    public sealed record Text(string Value) : RedateTarget;
}

/// 改重复任务的日期前要问的（N27）：固定日程的一期挪到日程里没有的日子。
/// `OccurrenceAfter`：更新规则以后，这一期的期次键。
public sealed record RescheduleQuestion(string TemplateId, string Title, LocalDay From, LocalDay To, LocalDay OccurrenceAfter);

/// 取消是 null。
public enum RescheduleAnswer
{
    /// 只移动这一份，规则不变。
    Exception,
    /// 改规则，以后的都跟着新日期。
    UpdateRule,
}

public enum RepeatMode { Schedule, AfterCompletion }

public enum RepeatState { Active, Waiting, Paused, Stopped }

/// RepeatPicker 编辑的内容。
/// <param name="Mode">固定日程，或完成后。</param>
/// <param name="Rule">RFC 5545 子集，可含 `UNTIL` 或 `COUNT`。</param>
/// <param name="Anchor">起算日。</param>
/// <param name="LeadDays">仅固定日程：有值时重复日是截止日，提前这么多天出现；0 = 当天截止。</param>
/// <param name="ReminderTime">提醒时刻 `HH:MM`。</param>
public sealed record RepeatSetting(
    RepeatMode Mode, string Rule, LocalDay? Anchor = null, int? LeadDays = null, string? ReminderTime = null);

/// 一条重复规则的当前值。`Setting.Rule` 不含 `UNTIL` / `COUNT`，它们在 `Until` / `Remaining` 里。
public sealed record RepeatRuleInfo(
    string Id, string TemplateId, RepeatState State, RepeatSetting Setting, LocalDay? Until, int? Remaining, LocalDay? NextDate);

/// 预览的一次：期次、出现日与截止日。
public readonly record struct RepeatPreviewItem(LocalDay Occurrence, LocalDay Appear, LocalDay? Deadline);

/// 尚未生成的期次（C4 的提醒排期用）。期次键是 `(RuleId, Occurrence)`。
public sealed record RepeatOccurrence(
    string RuleId, string TemplateId, string Title, LocalDay Occurrence, LocalDay Appear, LocalDay? Deadline, string? ReminderTime);

// 提醒对账（C4、design.md §4.6）

/// 核心 `plan_reminders` 的一条预约：键是 `item:<id>` 或 `occurrence:<rule>:<date>`，`Fire` 是本地墙钟。
public sealed record ReminderPlanEntry(string Key, string Title, string Fire);

/// 核心 `plan_reminders` 的结果。
public sealed record ReminderPlanSummary(
    ValueList<ReminderPlanEntry> Add, ValueList<string> Remove, ValueList<ReminderPlanEntry> Update,
    int Desired, int Covered, int Uncovered, string? EarliestUncovered, int BeyondCapacity, int Missed, string? EarliestMissed);
