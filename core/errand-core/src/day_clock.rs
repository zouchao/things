//! DayClock（design.md §4.2）：核心不直接依赖系统 API。界面层在启动、每分钟检查、
//! 系统唤醒和时区变化时调用 `Core::notify_system_event`，核心据此：
//!
//! 1. 补归档 `log_mode = 'next_day'` 且关闭日早于今天的未归档关闭项（系统维护，不进撤销栈）；
//! 2. 按出现日补生成固定日程的重复实例——M2 的 C1 接在 `generate_due_occurrences` 这里；
//! 3. 跨日或启动时调用 B1 的 `snapshot_if_due()`；
//! 4. 日期变化时发出 ChangeSet，列出成员真正变化的视图，加上分组随日期变化的今天和计划。
//!
//! 日期字段是本地日历日，时区变化不改写它们；只有「今天」随时钟改变。
//! 日期回拨（新日期早于上次处理的日期）不撤销已归档的记录，也不重复归档。

use crate::date::Day;
use crate::store::{bump_revision, set_setting, setting};
use crate::views;
use crate::{ChangeSet, Core, CoreError, SnapshotInfo};

/// 界面层转交的系统事件。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SystemEvent {
    /// 应用启动（核心打开之后）。
    Launch,
    /// 每分钟的定时检查：只在本地日变化时做事。
    Tick,
    /// 系统睡眠后唤醒。
    Wake,
    /// 系统时区变化。即使没跨日，界面层也要重新对账提醒（C4）。
    TimeZoneChanged,
}

/// 一次事件处理的结果，界面层据此决定是否对账提醒、提示快照失败。
#[derive(Debug, Clone, PartialEq, Default)]
pub struct DayReport {
    /// 上次处理到的本地日；第一次运行为 `None`。
    pub previous_day: Option<String>,
    pub today: String,
    /// 本地日与上次不同（含回拨）。
    pub day_changed: bool,
    /// 新日期早于上次处理的日期：用户或系统把时钟往回调了。
    pub clock_went_back: bool,
    /// 本次补归档的项。
    pub archived: Vec<String>,
    /// 本次补生成的重复副本（顶层项，不含项目副本里的子任务）。
    pub generated: Vec<String>,
    /// 做了的每日快照；内存库、今天已有快照时为 `None`。
    pub snapshot: Option<SnapshotInfo>,
    /// 快照失败不阻止跨日处理；错误码给界面提示（磁盘满等）。
    pub snapshot_error: Option<String>,
    /// 界面层需要重新对账提醒预约：日期变化、唤醒、时区变化、启动（design.md §4.6）。
    pub reconcile_reminders: bool,
}

const LAST_DAY: &str = "day_clock.last_day";

pub(crate) fn handle(
    core: &Core,
    event: SystemEvent,
) -> Result<(DayReport, Option<ChangeSet>), CoreError> {
    let today = core.today()?;
    let store = &core.store;
    let tx = store.write_tx()?;
    let previous = setting(&tx, LAST_DAY)?.and_then(|d| Day::parse(&d));
    let day_changed = previous != Some(today);
    let clock_went_back = previous.is_some_and(|p| today < p);
    let mut report = DayReport {
        previous_day: previous.map(|d| d.to_string()),
        today: today.to_string(),
        day_changed,
        clock_went_back,
        reconcile_reminders: day_changed || event != SystemEvent::Tick,
        ..DayReport::default()
    };
    if !day_changed && event == SystemEvent::Tick {
        return Ok((report, None));
    }
    // 成员：上次处理的日期下 vs 今天（归档、补生成之后），只看会变的项。第一次运行没有旧日期，用今天比较归档前后。
    let before = views::before_day_change(&tx, previous.unwrap_or(today), today)?;
    report.archived = crate::ops::archive_due(&tx, today)?;
    report.generated = generate_due_occurrences(&tx, today)?;
    let mut ids: Vec<String> = before.keys().cloned().collect();
    ids.extend(crate::repeat::with_children(&tx, &report.generated)?);
    let after = views::memberships(&tx, &ids, today)?;
    set_setting(&tx, LAST_DAY, &today.to_string())?;

    let (mut ids, mut views, lists) = views::changed_between(&before, &after);
    for id in report.archived.iter().chain(&report.generated) {
        if !ids.contains(id) {
            ids.push(id.clone());
        }
    }
    let notify = day_changed || !ids.is_empty();
    let change = if notify {
        if day_changed {
            // 今天、计划的分组和过期旗标，日志的今天、昨天组随日期变化，即使成员不变也要重查。
            for v in [
                crate::View::Today,
                crate::View::Upcoming,
                crate::View::Logbook,
            ] {
                if !views.contains(&v) {
                    views.push(v);
                }
            }
            views.sort_by_key(|v| views::view_rank(*v));
        }
        Some(ChangeSet {
            revision: bump_revision(&tx)?,
            ids,
            views,
            lists,
        })
    } else {
        None
    };
    tx.commit()?;

    // 跨日或启动后做每日快照；在写事务之外做，失败只记在报告里。
    if (day_changed || event == SystemEvent::Launch) && core.store.path().is_some() {
        match core.snapshot_if_due() {
            Ok(info) => report.snapshot = info,
            Err(e) => report.snapshot_error = Some(e.code().as_str().to_owned()),
        }
    }
    Ok((report, change))
}

/// 固定日程的重复实例补生成（design.md §4.3）：按出现日分批补齐到今天，不跳过积压；
/// 与补归档同一事务提交，返回新副本的 ID。规则与期次键见 `repeat.rs`。
fn generate_due_occurrences(
    conn: &rusqlite::Connection,
    today: Day,
) -> Result<Vec<String>, CoreError> {
    crate::repeat::generate_due(conn, today)
}
