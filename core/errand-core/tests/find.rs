//! Find Items（N43，Things 支持文章 9596775）：核心的只读查询——筛选、八种排序、上限。
//! 界面上的搜索不在这里（`search.rs`、`continue_search.rs` 一行没改）。

mod support;

use errand_core::{
    Command, Core, CreateTarget, DayStep, FindKind, FindQuery, FindSort, FindStart, ItemStatus,
    ListTarget, ReminderRange, StampRange, When, WhenInput, FIND_LIMIT,
};
use support::*;

/// 固定的时间戳（毫秒）：创建、完成的时间由命令写进去，区间比较不依赖真实时钟。
const T1: i64 = 1_000_000;
const T2: i64 = 2_000_000;
const T3: i64 = 3_000_000;

fn created(core: &Core, id: &str, at: i64) {
    run(
        core,
        Command::SetCreationDate {
            ids: vec![id.to_owned()],
            at,
        },
    );
}

fn completed_at(core: &Core, id: &str, at: i64, day: &str) {
    complete(core, &[&id.to_owned()]);
    run(
        core,
        Command::SetCompletionDate {
            ids: vec![id.to_owned()],
            at,
            day: day.into(),
        },
    );
}

fn found(core: &Core, query: FindQuery) -> Vec<String> {
    core.find_items(&query).unwrap()
}

/// 结果里可能有分组标题和领域，它们不在 items 表里：按类型分别读标题。
fn title(core: &Core, id: &str) -> String {
    if let Ok(info) = core.item_info(id) {
        return info.title;
    }
    let sidebar = core.sidebar().unwrap();
    for project in &sidebar.projects {
        for heading in core.headings(&project.id).unwrap() {
            if heading.id == id {
                return heading.title;
            }
        }
    }
    for area in &sidebar.areas {
        if area.id == id {
            return area.title.clone();
        }
    }
    panic!("no title for {id}")
}

fn titles_of(core: &Core, query: FindQuery) -> Vec<String> {
    found(core, query)
        .iter()
        .map(|id| title(core, id))
        .collect()
}

#[test]
fn filters_by_kind_title_notes_parent_and_id() {
    let (core, _) = core();
    let a = area(&core, "家务");
    let p = run(
        &core,
        Command::CreateProject {
            title: "搬家".into(),
            notes: "六月之前".into(),
            area: Some(a.clone()),
        },
    )
    .created_id()
    .unwrap();
    let h = heading(&core, &p, "打包");
    let in_heading = new_in(&core, "订纸箱", CreateTarget::Heading(h.clone()));
    let loose = inbox_todo(&core, "订车");
    run(
        &core,
        Command::Edit {
            id: loose.clone(),
            title: None,
            notes: Some("比价三家".into()),
        },
    );

    // 类型：项目、分组标题、领域各自成一类。
    for (kind, want) in [
        (FindKind::Project, vec!["搬家"]),
        (FindKind::Heading, vec!["打包"]),
        (FindKind::Area, vec!["家务"]),
    ] {
        assert_eq!(
            titles_of(
                &core,
                FindQuery {
                    kind: Some(kind),
                    ..Default::default()
                }
            ),
            want,
            "{}",
            kind.as_str()
        );
    }
    // 标题是「含有这段文字」，大小写不论。
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                title: Some("订".into()),
                ..Default::default()
            }
        ),
        vec!["订纸箱", "订车"]
    );
    // 备注只在任务、项目上有。
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                notes: Some("三家".into()),
                ..Default::default()
            }
        ),
        vec!["订车"]
    );
    // 所属：任务的分组标题不算 Parent（Things 的 Parent 是项目或领域）。
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                parent_id: Some(p.clone()),
                ..Default::default()
            }
        ),
        vec!["打包", "订纸箱"]
    );
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                parent_id: Some(a.clone()),
                ..Default::default()
            }
        ),
        vec!["搬家"]
    );
    // ID：只返回那一项。
    assert_eq!(
        found(
            &core,
            FindQuery {
                id: Some(in_heading.clone()),
                ..Default::default()
            }
        ),
        vec![in_heading.clone()]
    );
    assert!(found(
        &core,
        FindQuery {
            id: Some("nope".into()),
            ..Default::default()
        }
    )
    .is_empty());
    // 收件箱。
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                is_inbox: Some(true),
                ..Default::default()
            }
        ),
        vec!["订车"]
    );
}

#[test]
fn filters_by_start_start_date_deadline_and_status() {
    let (core, _) = core();
    let today = inbox_todo(&core, "今天");
    let later = inbox_todo(&core, "以后");
    let someday = inbox_todo(&core, "某天");
    let anytime = anytime(&core, "随时");
    on(&core, &[&today], D);
    on(&core, &[&later], "2026-12-30");
    set_when(&core, &[&someday], WhenInput::Someday);
    deadline(&core, &[&anytime], "2026-12-25");
    complete(&core, &[&someday]);

    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                start: Some(FindStart::OnDate),
                ..Default::default()
            }
        ),
        vec!["今天", "以后"]
    );
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                start_date: Some("2026-12-30".into()),
                ..Default::default()
            }
        ),
        vec!["以后"]
    );
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                deadline: Some("2026-12-25".into()),
                ..Default::default()
            }
        ),
        vec!["随时"]
    );
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                status: Some(ItemStatus::Completed),
                ..Default::default()
            }
        ),
        vec!["某天"]
    );
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                is_logged: Some(false),
                status: Some(ItemStatus::Open),
                ..Default::default()
            }
        ),
        vec!["今天", "以后", "随时"]
    );
}

#[test]
fn evening_means_this_evening_not_just_the_flag() {
    let (core, _) = core();
    let tonight = inbox_todo(&core, "今晚");
    let tomorrow_night = inbox_todo(&core, "明晚");
    let plain = inbox_todo(&core, "平常");
    run(
        &core,
        Command::SetWhen {
            ids: vec![tonight.clone()],
            when: WhenInput::Evening,
        },
    );
    // 今晚挪到明天：今晚的标记留着，但「今晚」这一组只在当天成立
    // （Things：Not Evening「includes all items that are not even in Today」）。
    run(
        &core,
        Command::SetWhen {
            ids: vec![tomorrow_night.clone()],
            when: WhenInput::Evening,
        },
    );
    run(
        &core,
        Command::ShiftWhen {
            ids: vec![tomorrow_night.clone()],
            step: DayStep::NextDay,
        },
    );
    assert_eq!(
        core.item(&tomorrow_night).unwrap().when,
        When::On {
            date: "2026-12-19".into(),
            evening: true,
        }
    );

    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                evening: Some(true),
                ..Default::default()
            }
        ),
        vec!["今晚"]
    );
    let not = titles_of(
        &core,
        FindQuery {
            evening: Some(false),
            ..Default::default()
        },
    );
    assert_eq!(not, vec!["明晚", "平常"]);
    let _ = plain;
}

#[test]
fn tag_and_all_matching_tags_differ_on_inheritance() {
    let (core, _) = core();
    let work = run(
        &core,
        Command::CreateTag {
            title: "工作".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    let a = area(&core, "公司");
    run(
        &core,
        Command::SetTags {
            ids: vec![a.clone()],
            add: vec![work.clone()],
            remove: vec![],
        },
    );
    let p = run(
        &core,
        Command::CreateProject {
            title: "项目".into(),
            notes: String::new(),
            area: Some(a.clone()),
        },
    )
    .created_id()
    .unwrap();
    let child = new_in(&core, "子任务", CreateTarget::Project(p.clone()));
    let direct = inbox_todo(&core, "直接打的");
    run(
        &core,
        Command::SetTags {
            ids: vec![direct.clone()],
            add: vec![work.clone()],
            remove: vec![],
        },
    );

    // 直接打上的：只有那一个任务。
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                tag: Some(work.clone()),
                ..Default::default()
            }
        ),
        vec!["直接打的", "公司"]
    );
    // 含继承：领域自己、领域里的项目、项目里的任务都算。
    let all = titles_of(
        &core,
        FindQuery {
            all_matching_tags: Some(work.clone()),
            ..Default::default()
        },
    );
    assert_eq!(all, vec!["项目", "子任务", "直接打的", "公司"]);
    let _ = child;
}

#[test]
fn creation_modification_and_completion_ranges_are_inclusive() {
    let (core, _) = core();
    let a = inbox_todo(&core, "甲");
    let b = inbox_todo(&core, "乙");
    let c = inbox_todo(&core, "丙");
    created(&core, &a, T1);
    created(&core, &b, T2);
    created(&core, &c, T3);

    let range = |from: Option<i64>, to: Option<i64>| FindQuery {
        creation_date: Some(StampRange { from, to }),
        ..Default::default()
    };
    assert_eq!(
        titles_of(&core, range(Some(T2), Some(T3))),
        vec!["乙", "丙"]
    );
    assert_eq!(titles_of(&core, range(Some(T2), Some(T2))), vec!["乙"]);
    assert_eq!(titles_of(&core, range(None, Some(T1))), vec!["甲"]);
    assert_eq!(titles_of(&core, range(Some(T3), None)), vec!["丙"]);
    assert!(titles_of(&core, range(Some(T3 + 1), None)).is_empty());

    // 修改时间就是真实时钟：过去的一端全在，未来的一端全不在。
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    let modified = |r: StampRange| FindQuery {
        modification_date: Some(r),
        ..Default::default()
    };
    assert_eq!(
        titles_of(
            &core,
            modified(StampRange {
                from: None,
                to: Some(now + 60_000)
            })
        )
        .len(),
        3
    );
    assert!(titles_of(
        &core,
        modified(StampRange {
            from: Some(now + 60_000),
            to: None
        })
    )
    .is_empty());

    // 完成时间：未关闭的项没有完成时间，任何区间都不命中。
    completed_at(&core, &a, T1, "2026-12-01");
    completed_at(&core, &b, T3, "2026-12-03");
    let done = |r: StampRange| FindQuery {
        completion_date: Some(r),
        ..Default::default()
    };
    assert_eq!(
        titles_of(
            &core,
            done(StampRange {
                from: Some(T1),
                to: Some(T2)
            })
        ),
        vec!["甲"]
    );
    assert_eq!(
        titles_of(
            &core,
            done(StampRange {
                from: Some(T2),
                to: None
            })
        ),
        vec!["乙"]
    );
    let _ = c;
}

#[test]
fn reminder_range_compares_local_wall_clock() {
    let (core, _) = core();
    let early = inbox_todo(&core, "早上");
    let late = inbox_todo(&core, "晚上");
    let none = inbox_todo(&core, "没有提醒");
    on(&core, &[&early, &late], D);
    set_reminder(&core, &early, "09:00");
    set_reminder(&core, &late, "20:30");

    let ask = |from: Option<&str>, to: Option<&str>| FindQuery {
        reminder_date: Some(ReminderRange {
            from: from.map(str::to_owned),
            to: to.map(str::to_owned),
        }),
        ..Default::default()
    };
    assert_eq!(
        titles_of(&core, ask(Some("2026-12-18T12:00"), None)),
        vec!["晚上"]
    );
    assert_eq!(
        titles_of(&core, ask(None, Some("2026-12-18T12:00"))),
        vec!["早上"]
    );
    assert_eq!(
        titles_of(
            &core,
            ask(Some("2026-12-18T09:00"), Some("2026-12-18T09:00"))
        ),
        vec!["早上"]
    );
    // 没有提醒的项在任何提醒区间里都不命中。
    let all = titles_of(&core, ask(Some("1970-01-01T00:00"), None));
    assert_eq!(all, vec!["早上", "晚上"]);
    let _ = none;
}

#[test]
fn sorts_by_each_of_the_eight_methods() {
    let (core, _) = core();
    // 手动顺序是丙、甲、乙；标题、日期的顺序都不同。
    let c = inbox_todo(&core, "丙");
    let a = inbox_todo(&core, "甲");
    let b = inbox_todo(&core, "乙");
    created(&core, &c, T3);
    created(&core, &a, T1);
    created(&core, &b, T2);
    on(&core, &[&c], "2026-12-25");
    on(&core, &[&a], "2026-12-20");
    set_reminder(&core, &c, "08:00");
    set_reminder(&core, &a, "22:00");
    deadline(&core, &[&c], "2026-12-31");
    deadline(&core, &[&b], "2026-12-24");
    completed_at(&core, &b, T2, "2026-12-10");

    let sorted = |s: FindSort| {
        titles_of(
            &core,
            FindQuery {
                sort: Some(s),
                ..Default::default()
            },
        )
    };
    // 规范化只折叠大小写和全角，中文原样：按码位排（丙 U+4E19 < 乙 U+4E59 < 甲 U+7532）。
    assert_eq!(sorted(FindSort::Title), vec!["丙", "乙", "甲"]);
    assert_eq!(sorted(FindSort::Start), vec!["甲", "丙", "乙"]); // 没有开始日的在最后
    assert_eq!(sorted(FindSort::Reminder), vec!["甲", "丙", "乙"]);
    assert_eq!(sorted(FindSort::Deadline), vec!["乙", "丙", "甲"]);
    assert_eq!(sorted(FindSort::Completion), vec!["乙", "丙", "甲"]);
    assert_eq!(sorted(FindSort::Creation), vec!["甲", "乙", "丙"]);
    // 修改时间：完成乙最后动它，创建时间是最后一次写。
    assert_eq!(sorted(FindSort::Modification).last().unwrap(), "乙");
    // 随机：还是那三项，顺序不作要求。
    let mut random = sorted(FindSort::Random);
    random.sort();
    assert_eq!(random, vec!["丙", "乙", "甲"]);
    // 不指定排序：库里的手动顺序。
    assert_eq!(
        titles_of(&core, FindQuery::default()),
        vec!["丙", "甲", "乙"]
    );
}

#[test]
fn title_sort_ignores_case_and_width() {
    let (core, _) = core();
    inbox_todo(&core, "banana");
    inbox_todo(&core, "Apple");
    inbox_todo(&core, "ＣＨＥＲＲＹ");
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                sort: Some(FindSort::Title),
                ..Default::default()
            }
        ),
        vec!["Apple", "banana", "ＣＨＥＲＲＹ"]
    );
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                title: Some("cherry".into()),
                ..Default::default()
            }
        ),
        vec!["ＣＨＥＲＲＹ"]
    );
}

#[test]
fn limit_is_capped_at_five_hundred_and_zero_returns_nothing() {
    let (core, _) = core();
    for n in 0..(FIND_LIMIT + 5) {
        inbox_todo(&core, &format!("任务 {n}"));
    }
    assert_eq!(found(&core, FindQuery::default()).len(), FIND_LIMIT);
    assert_eq!(
        found(
            &core,
            FindQuery {
                limit: FIND_LIMIT + 100,
                ..Default::default()
            }
        )
        .len(),
        FIND_LIMIT
    );
    assert_eq!(
        found(
            &core,
            FindQuery {
                limit: 3,
                ..Default::default()
            }
        )
        .len(),
        3
    );
    assert!(found(
        &core,
        FindQuery {
            limit: 0,
            ..Default::default()
        }
    )
    .is_empty());
}

#[test]
fn the_range_covers_trashed_logged_and_repeating_items_and_moves() {
    let (core, _) = core();
    let trashed = inbox_todo(&core, "垃圾箱里的");
    let logged = inbox_todo(&core, "日志里的");
    delete(&core, &[&trashed]);
    complete(&core, &[&logged]);
    run(&core, Command::LogCompleted);
    let template = inbox_todo(&core, "每周");
    run(
        &core,
        Command::SetRepeat {
            id: template.clone(),
            spec: errand_core::RepeatSpec {
                mode: errand_core::RepeatMode::Schedule,
                rrule: "FREQ=WEEKLY".into(),
                anchor: Some(D.into()),
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    let all = titles_of(&core, FindQuery::default());
    for want in ["垃圾箱里的", "日志里的", "每周"] {
        assert!(
            all.contains(&want.to_string()),
            "{want} missing from {all:?}"
        );
    }
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                is_logged: Some(true),
                ..Default::default()
            }
        ),
        vec!["日志里的"]
    );
    // 移动到项目里：Parent 跟着变。
    let p = project(&core, "项目");
    move_to(&core, &[&trashed], ListTarget::Project(p.clone()));
    assert_eq!(
        titles_of(
            &core,
            FindQuery {
                parent_id: Some(p),
                ..Default::default()
            }
        ),
        vec!["垃圾箱里的"]
    );
}
