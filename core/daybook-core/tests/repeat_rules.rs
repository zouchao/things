//! 重复规则计算（design.md §4.8）：纯函数 `repeat_dates`。预览、提醒和实际生成共用它。

use daybook_core::{repeat_dates, ErrorCode};

fn dates(rrule: &str, anchor: &str, n: usize) -> Vec<String> {
    repeat_dates(rrule, anchor, None, n).unwrap_or_else(|e| panic!("{rrule}: {e}"))
}

fn after(rrule: &str, anchor: &str, from: &str, n: usize) -> Vec<String> {
    repeat_dates(rrule, anchor, Some(from), n).unwrap()
}

#[test]
fn daily_with_interval() {
    assert_eq!(
        dates("FREQ=DAILY;INTERVAL=3", "2026-12-30", 3),
        ["2026-12-30", "2027-01-02", "2027-01-05"]
    );
    assert_eq!(
        dates("FREQ=DAILY", "2026-12-18", 2),
        ["2026-12-18", "2026-12-19"]
    );
}

#[test]
fn weekly_defaults_to_the_anchor_weekday() {
    // 2026-12-18 是周五。
    assert_eq!(
        dates("FREQ=WEEKLY", "2026-12-18", 3),
        ["2026-12-18", "2026-12-25", "2027-01-01"]
    );
}

#[test]
fn weekly_with_several_weekdays_starts_on_or_after_the_anchor() {
    assert_eq!(
        dates("FREQ=WEEKLY;BYDAY=MO,WE", "2026-12-16", 4),
        ["2026-12-16", "2026-12-21", "2026-12-23", "2026-12-28"]
    );
}

/// §4.8：以 anchor 所在周为第 0 周，只在周序号 % INTERVAL == 0 的周取 BYDAY。
#[test]
fn every_other_week_counts_weeks_from_the_anchor_week() {
    // 锚点周三 12-16，所在周从 12-14 开始；同周的周一 12-14 早于锚点，不算。
    assert_eq!(
        dates("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE", "2026-12-16", 5),
        [
            "2026-12-16",
            "2026-12-28",
            "2026-12-30",
            "2027-01-11",
            "2027-01-13"
        ]
    );
    // 锚点在周日：周一开始的周里，周日是最后一天。
    assert_eq!(
        dates("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO", "2026-12-20", 2),
        ["2026-12-28", "2027-01-11"]
    );
}

/// UX19 前半：1 月 31 日固定每月。2 月落到 28 日，规则不变，3 月回到 31 日。
#[test]
fn month_end_falls_back_without_changing_the_rule() {
    assert_eq!(
        dates("FREQ=MONTHLY;BYMONTHDAY=31", "2027-01-31", 5),
        [
            "2027-01-31",
            "2027-02-28",
            "2027-03-31",
            "2027-04-30",
            "2027-05-31"
        ]
    );
    // 不写 BYMONTHDAY 时取锚点的日；从 2 月之后继续算仍然回到 31 日。
    assert_eq!(
        after("FREQ=MONTHLY", "2027-01-31", "2027-02-28", 1),
        ["2027-03-31"]
    );
    // 闰年 2 月落到 29 日。
    assert_eq!(
        after("FREQ=MONTHLY;BYMONTHDAY=30", "2028-01-30", "2028-01-30", 1),
        ["2028-02-29"]
    );
}

#[test]
fn last_day_of_month_is_bymonthday_minus_one() {
    assert_eq!(
        dates("FREQ=MONTHLY;BYMONTHDAY=-1", "2027-01-05", 3),
        ["2027-01-31", "2027-02-28", "2027-03-31"]
    );
}

#[test]
fn several_month_days_that_fall_back_to_the_same_day_appear_once() {
    assert_eq!(
        dates("FREQ=MONTHLY;BYMONTHDAY=15,30", "2027-02-01", 4),
        ["2027-02-15", "2027-02-28", "2027-03-15", "2027-03-30"]
    );
}

#[test]
fn monthly_interval_counts_months_from_the_anchor() {
    assert_eq!(
        dates("FREQ=MONTHLY;INTERVAL=3;BYMONTHDAY=10", "2026-12-18", 3),
        ["2027-03-10", "2027-06-10", "2027-09-10"]
    );
}

#[test]
fn nth_weekday_of_the_month() {
    assert_eq!(
        dates("FREQ=MONTHLY;BYDAY=2TU", "2026-12-01", 3),
        ["2026-12-08", "2027-01-12", "2027-02-09"]
    );
    assert_eq!(
        dates("FREQ=MONTHLY;BYDAY=-1FR", "2026-12-01", 2),
        ["2026-12-25", "2027-01-29"]
    );
}

/// §4.8：每月不存在的第 N 个星期几跳过该月（不回落）。
#[test]
fn a_missing_fifth_weekday_skips_the_month() {
    assert_eq!(
        dates("FREQ=MONTHLY;BYDAY=5MO", "2026-12-01", 3),
        ["2027-03-29", "2027-05-31", "2027-08-30"]
    );
}

/// UX19 后半：2024 年 2 月 29 日每年，非闰年落到 28 日，2028 年回到 29 日。
#[test]
fn leap_day_falls_back_to_the_28th_in_common_years() {
    assert_eq!(
        dates("FREQ=YEARLY", "2024-02-29", 5),
        [
            "2024-02-29",
            "2025-02-28",
            "2026-02-28",
            "2027-02-28",
            "2028-02-29"
        ]
    );
}

#[test]
fn until_is_inclusive_and_count_limits_the_series() {
    assert_eq!(
        dates("FREQ=WEEKLY;UNTIL=20270101", "2026-12-18", 10),
        ["2026-12-18", "2026-12-25", "2027-01-01"]
    );
    assert_eq!(
        dates("FREQ=DAILY;UNTIL=2026-12-19", "2026-12-18", 10),
        ["2026-12-18", "2026-12-19"]
    );
    assert_eq!(
        dates("FREQ=DAILY;COUNT=2", "2026-12-18", 10),
        ["2026-12-18", "2026-12-19"]
    );
    // COUNT 从锚点起算，`after` 只是跳过前面的期次。
    assert_eq!(
        after("FREQ=DAILY;COUNT=3", "2026-12-18", "2026-12-18", 10),
        ["2026-12-19", "2026-12-20"]
    );
}

#[test]
fn after_skips_dates_on_or_before_it() {
    assert_eq!(
        after("FREQ=WEEKLY;BYDAY=MO", "2026-12-14", "2026-12-21", 2),
        ["2026-12-28", "2027-01-04"]
    );
}

#[test]
fn invalid_rules_are_rejected() {
    for bad in [
        "",
        "INTERVAL=2",
        "FREQ=HOURLY",
        "FREQ=DAILY;INTERVAL=0",
        "FREQ=DAILY;INTERVAL=x",
        "FREQ=WEEKLY;BYDAY=XX",
        "FREQ=WEEKLY;BYDAY=2MO",
        "FREQ=MONTHLY;BYMONTHDAY=32",
        "FREQ=MONTHLY;BYMONTHDAY=0",
        "FREQ=DAILY;COUNT=0",
        "FREQ=DAILY;UNTIL=2026-02-30",
        "FREQ=DAILY;UNTIL=20270101;COUNT=3",
        "FREQ=DAILY;BYSETPOS=1",
        "FREQ=DAILY;FREQ=WEEKLY",
    ] {
        let err = repeat_dates(bad, "2026-12-18", None, 1).unwrap_err();
        assert_eq!(err.code(), ErrorCode::InvalidArgument, "{bad}");
    }
    let err = repeat_dates("FREQ=DAILY", "2026-02-30", None, 1).unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument);
}

#[test]
fn a_series_that_never_occurs_stops_instead_of_looping() {
    // 每年的 2 月 30 日不存在于任何年，但年规则按锚点回落，所以构造一个
    // 真正永远不出现的：UNTIL 早于锚点。
    assert!(dates("FREQ=DAILY;UNTIL=20261201", "2026-12-18", 3).is_empty());
}

// ---------- I4：Things 的日期规则列表（「＋」添加多条，每月第三个周二，每年 3月15日） ----------

/// 每月第 N 个星期几（Things：every 3rd Tuesday）。
#[test]
fn every_third_tuesday_of_the_month() {
    assert_eq!(
        dates("FREQ=MONTHLY;BYDAY=3TU", "2026-12-01", 3),
        ["2026-12-15", "2027-01-19", "2027-02-16"]
    );
}

/// 每月最后一个工作日 / 第一个周末日：星期几的集合加 BYSETPOS（RFC 5545）。
#[test]
fn last_weekday_and_first_weekend_day_of_the_month() {
    assert_eq!(
        dates(
            "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
            "2026-12-01",
            3
        ),
        ["2026-12-31", "2027-01-29", "2027-02-26"]
    );
    assert_eq!(
        dates("FREQ=MONTHLY;BYDAY=SA,SU;BYSETPOS=1", "2026-12-01", 3),
        ["2026-12-05", "2027-01-02", "2027-02-06"]
    );
}

/// 每年的某月某日、某月第 N 个星期几。
#[test]
fn yearly_on_a_month_and_day_or_an_nth_weekday() {
    assert_eq!(
        dates("FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=15", "2026-12-21", 3),
        ["2027-03-15", "2028-03-15", "2029-03-15"]
    );
    // 11 月第 4 个周四。
    assert_eq!(
        dates("FREQ=YEARLY;BYMONTH=11;BYDAY=4TH", "2026-01-01", 3),
        ["2026-11-26", "2027-11-25", "2028-11-23"]
    );
    // 一个月份里的第 N 个工作日：BYSETPOS 在这个月里挑。2027-03-31 周三，2028-03-31 周五。
    assert_eq!(
        dates(
            "FREQ=YEARLY;BYMONTH=3;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
            "2026-12-21",
            2
        ),
        ["2027-03-31", "2028-03-31"]
    );
    // 每年 2 月 29 日：非闰年落到 28 日（和锚点回落一致）。
    assert_eq!(
        dates("FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=29", "2027-01-01", 2),
        ["2027-02-28", "2028-02-29"]
    );
}

/// 「＋」加的几条日期规则：每行一条 RRULE，共用频率和间隔，日期取并集、去重、升序。
#[test]
fn several_day_rules_are_a_union() {
    assert_eq!(
        dates(
            "FREQ=MONTHLY;BYDAY=3TU\nFREQ=MONTHLY;BYMONTHDAY=1,15",
            "2026-12-01",
            6
        ),
        [
            "2026-12-01",
            "2026-12-15",
            "2027-01-01",
            "2027-01-15",
            "2027-01-19",
            "2027-02-01"
        ]
    );
    // 两条规则落在同一天只算一次（2027-06-15 是第三个周二）。
    assert_eq!(
        after(
            "FREQ=MONTHLY;BYDAY=3TU\nFREQ=MONTHLY;BYMONTHDAY=15",
            "2026-12-01",
            "2027-06-01",
            2
        ),
        ["2027-06-15", "2027-07-15"]
    );
    assert_eq!(
        dates(
            "FREQ=YEARLY;BYMONTH=3;BYMONTHDAY=15\nFREQ=YEARLY;BYMONTH=9;BYMONTHDAY=1",
            "2026-12-21",
            3
        ),
        ["2027-03-15", "2027-09-01", "2028-03-15"]
    );
    // UNTIL、COUNT 作用于并集。
    assert_eq!(
        dates(
            "FREQ=MONTHLY;BYMONTHDAY=1;COUNT=3\nFREQ=MONTHLY;BYMONTHDAY=15",
            "2026-12-01",
            10
        ),
        ["2026-12-01", "2026-12-15", "2027-01-01"]
    );
}

#[test]
fn invalid_day_rules_are_rejected() {
    for bad in [
        // 几行的频率或间隔不同
        "FREQ=MONTHLY;BYMONTHDAY=1\nFREQ=WEEKLY",
        "FREQ=MONTHLY;BYMONTHDAY=1\nFREQ=MONTHLY;INTERVAL=2;BYMONTHDAY=2",
        // 几行的 UNTIL 不同
        "FREQ=DAILY;UNTIL=20270101\nFREQ=DAILY;UNTIL=20270102",
        // BYSETPOS 只配星期几的集合
        "FREQ=MONTHLY;BYSETPOS=1",
        "FREQ=MONTHLY;BYMONTHDAY=1;BYSETPOS=1",
        "FREQ=MONTHLY;BYDAY=MO;BYSETPOS=0",
        "FREQ=MONTHLY;BYDAY=MO;BYSETPOS=6",
        "FREQ=WEEKLY;BYDAY=MO;BYSETPOS=1",
        // 每年的 BYSETPOS 只在一个月份里挑
        "FREQ=YEARLY;BYMONTH=3,4;BYDAY=MO,TU;BYSETPOS=1",
        "FREQ=YEARLY;BYDAY=MO,TU;BYSETPOS=1",
        // BYMONTH 只用于每年；每年的星期几、日子要指明月份
        "FREQ=MONTHLY;BYMONTH=3",
        "FREQ=YEARLY;BYMONTH=13",
        "FREQ=YEARLY;BYMONTHDAY=15",
        "FREQ=YEARLY;BYDAY=4TH",
        "",
        "\n",
    ] {
        let err = repeat_dates(bad, "2026-12-18", None, 1).unwrap_err();
        assert_eq!(err.code(), ErrorCode::InvalidArgument, "{bad:?}");
    }
}
