//! K4：领域照 Things（article 6037627「Split Up Areas」、2803581「Using Tags」）。
//! - 领域是长期的：不能完成、不能取消。
//! - 领域可以打标签；领域里的任务（直接的、它的项目里的、项目分组标题下的）继承这些标签，
//!   项目里的任务也继承项目的标签。继承的标签不出现在行上（`tag_ids`），但筛选、标签视图都算。
//! - 设置「在今天列表中分组」：今天（普通组和今晚）按领域、项目分组，行上不再有所属的灰字。

mod support;

use errand_core::{
    Command, ContainerKind, CoreError, CreateTarget, ItemStatus, ListKey, ListQuery, ListTarget,
    PageKey, SearchScope, SectionKind, View, ViewKey, WhenInput,
};
use support::*;

fn tag(core: &errand_core::Core, title: &str) -> String {
    run(
        core,
        Command::CreateTag {
            title: title.into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap()
}

fn tag_under(core: &errand_core::Core, title: &str, parent: &str) -> String {
    run(
        core,
        Command::CreateTag {
            title: title.into(),
            parent: Some(parent.into()),
        },
    )
    .created_id()
    .unwrap()
}

fn set_tags(core: &errand_core::Core, list: &[&String], add: &[&String], remove: &[&String]) {
    run(
        core,
        Command::SetTags {
            ids: ids(list),
            add: ids(add),
            remove: ids(remove),
        },
    );
}

fn project_in(core: &errand_core::Core, title: &str, area: &str) -> String {
    run(
        core,
        Command::CreateProject {
            title: title.into(),
            notes: String::new(),
            area: Some(area.into()),
        },
    )
    .created_id()
    .unwrap()
}

/// 列表页里（筛选后）的行标题。
fn page(core: &errand_core::Core, key: PageKey, tag: Option<&String>) -> Vec<String> {
    core.list_page(&ListQuery {
        key,
        tags: tag.cloned().into_iter().collect(),
        hide_later: false,
    })
    .unwrap()
    .rows()
    .map(|r| r.title.clone())
    .collect()
}

fn system(v: View) -> PageKey {
    PageKey::View(ViewKey::System(v))
}

fn area_tags(core: &errand_core::Core, area: &str) -> Vec<String> {
    core.sidebar()
        .unwrap()
        .areas
        .into_iter()
        .find(|a| a.id == area)
        .unwrap()
        .tag_ids
}

// MARK: 领域是长期的

#[test]
fn areas_cannot_be_completed_or_canceled() {
    let (core, _) = core();
    let a = area(&core, "家务");
    let t = new_in(&core, "倒垃圾", CreateTarget::Area(a.clone()));
    for command in [
        Command::Complete {
            ids: vec![a.clone()],
        },
        Command::Cancel {
            ids: vec![a.clone()],
        },
        Command::Close {
            ids: vec![a.clone()],
            status: ItemStatus::Completed,
            remaining: None,
        },
        // 和任务一起选中也整组拒绝，任务不被完成。
        Command::Complete {
            ids: vec![t.clone(), a.clone()],
        },
    ] {
        let id = command.id();
        match core.execute(command) {
            Err(CoreError::Invalid { reason }) => {
                assert!(reason.contains("area"), "{id}: {reason}")
            }
            other => panic!("{id}: expected invalid_argument, got {other:?}"),
        }
    }
    assert_eq!(row(&core, &t).status, ItemStatus::Open);
    assert!(core.sidebar().unwrap().areas.iter().any(|x| x.id == a));
}

// MARK: 领域标签

#[test]
fn an_area_carries_tags_and_undo_takes_them_back() {
    let (core, _) = core();
    let a = area(&core, "摄影社");
    let club = tag(&core, "社团");
    let work = tag(&core, "工作");
    set_tags(&core, &[&a], &[&club, &work], &[]);
    // 按标签窗口的顺序。
    assert_eq!(area_tags(&core, &a), vec![club.clone(), work.clone()]);
    let states = core.tag_states(std::slice::from_ref(&a)).unwrap();
    assert_eq!(states.len(), 2);
    assert!(states.iter().all(|s| !s.mixed));

    set_tags(&core, &[&a], &[], &[&work]);
    assert_eq!(area_tags(&core, &a), vec![club.clone()]);
    undo(&core);
    assert_eq!(area_tags(&core, &a), vec![club.clone(), work.clone()]);
    undo(&core);
    assert!(area_tags(&core, &a).is_empty());
    run(&core, Command::Redo);
    assert_eq!(area_tags(&core, &a), vec![club.clone(), work.clone()]);

    // ⌃ + 快捷键：领域也能开关。
    run(
        &core,
        Command::ToggleTag {
            ids: vec![a.clone()],
            tag: club.clone(),
        },
    );
    assert_eq!(area_tags(&core, &a), vec![work.clone()]);

    // 删除标签：领域上也去掉；撤销回来。
    run(&core, Command::DeleteTag { id: work.clone() });
    assert!(area_tags(&core, &a).is_empty());
    undo(&core);
    assert_eq!(area_tags(&core, &a), vec![work.clone()]);

    // 标签编辑器里新建并加上（G2）。
    let new = run(
        &core,
        Command::CreateTagOn {
            title: "新标签".into(),
            ids: vec![a.clone()],
        },
    )
    .created_id()
    .unwrap();
    assert_eq!(area_tags(&core, &a), vec![work.clone(), new]);
}

#[test]
fn tagging_an_area_with_a_missing_tag_writes_nothing() {
    let (core, _) = core();
    let a = area(&core, "家务");
    let err = core
        .execute(Command::SetTags {
            ids: vec![a.clone()],
            add: vec!["missing".into()],
            remove: vec![],
        })
        .unwrap_err();
    assert!(matches!(err, CoreError::NotFound { .. }), "{err:?}");
    assert!(area_tags(&core, &a).is_empty());
}

/// Things 的摄影社例子：领域打上「社团」，它的任务、它的项目里的任务（含分组标题下的）都算有这个标签。
struct Club {
    core: errand_core::Core,
    area: String,
    project: String,
    club: String,
    loose: String,
    in_area: String,
    in_project: String,
    under_heading: String,
}

fn club() -> Club {
    let (core, _) = core();
    let a = area(&core, "摄影社");
    let p = project_in(&core, "学生展览", &a);
    let h = heading(&core, &p, "布展");
    let club = tag(&core, "社团");
    let loose = anytime(&core, "倒垃圾");
    let in_area = new_in(&core, "订场地", CreateTarget::Area(a.clone()));
    let in_project = new_in(&core, "写照片说明", CreateTarget::Project(p.clone()));
    let under_heading = new_in(&core, "借展板", CreateTarget::Heading(h));
    set_when(
        &core,
        &[&loose, &in_area, &in_project, &under_heading],
        WhenInput::Today,
    );
    set_tags(&core, &[&a], &[&club], &[]);
    Club {
        core,
        area: a,
        project: p,
        club,
        loose,
        in_area,
        in_project,
        under_heading,
    }
}

#[test]
fn to_dos_inherit_area_tags_but_rows_show_only_their_own() {
    let c = club();
    for id in [&c.in_area, &c.in_project, &c.under_heading] {
        let r = row(&c.core, id);
        assert!(
            r.tag_ids.is_empty(),
            "inherited tags are not shown on the row"
        );
        assert_eq!(r.inherited_tag_ids, vec![c.club.clone()], "{}", r.title);
    }
    assert!(row(&c.core, &c.loose).inherited_tag_ids.is_empty());
    // 项目自己也在领域里。
    assert_eq!(
        row(&c.core, &c.project).inherited_tag_ids,
        vec![c.club.clone()]
    );
    // 自己也打了同一个标签：只算自己的，不重复。
    set_tags(&c.core, &[&c.in_area], &[&c.club], &[]);
    let r = row(&c.core, &c.in_area);
    assert_eq!(r.tag_ids, vec![c.club.clone()]);
    assert!(r.inherited_tag_ids.is_empty());
}

#[test]
fn filters_and_tag_lists_include_inherited_tags() {
    let c = club();
    let want = vec!["订场地", "写照片说明", "借展板"];
    // 今天顶上的筛选条有这个标签，点它只剩这个领域的任务。
    let today = c
        .core
        .list_page(&ListQuery {
            key: system(View::Today),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap();
    assert_eq!(today.tags, vec![c.club.clone()]);
    assert_eq!(page(&c.core, system(View::Today), Some(&c.club)), want);
    assert_eq!(page(&c.core, system(View::Anytime), Some(&c.club)), want);
    // 全应用的标签视图（快速查找的标签结果）。
    let mut tagged = page(&c.core, PageKey::Tag(c.club.clone()), None);
    tagged.sort();
    let mut expected: Vec<String> = ["订场地", "写照片说明", "借展板", "学生展览"]
        .iter()
        .map(|s| s.to_string())
        .collect();
    expected.sort();
    assert_eq!(tagged, expected, "the area's project is tagged too");
    // 计划：明天的任务也一样。
    run(
        &c.core,
        Command::SetWhen {
            ids: vec![c.in_area.clone()],
            when: WhenInput::On("2026-12-19".into()),
        },
    );
    assert_eq!(
        page(&c.core, system(View::Upcoming), Some(&c.club)),
        vec!["订场地"]
    );
}

#[test]
fn a_parent_tag_on_an_area_matches_a_filter_by_the_parent_only() {
    let c = club();
    let school = tag(&c.core, "学校");
    let sub = tag_under(&c.core, "社团活动", &school);
    set_tags(&c.core, &[&c.area], &[&sub], &[&c.club]);
    // 按父标签筛选包括子标签（与直接打的标签同一规则）。
    assert_eq!(
        page(&c.core, system(View::Today), Some(&school)),
        vec!["订场地", "写照片说明", "借展板"]
    );
}

#[test]
fn to_dos_in_a_project_inherit_the_project_tags() {
    let (core, _) = core();
    let p = project(&core, "季度计划");
    let h = heading(&core, &p, "第一周");
    let work = tag(&core, "工作");
    let a = new_in(&core, "写周报", CreateTarget::Project(p.clone()));
    let b = new_in(&core, "开会", CreateTarget::Heading(h));
    let other = anytime(&core, "买菜");
    set_tags(&core, &[&p], &[&work], &[]);
    assert_eq!(row(&core, &a).inherited_tag_ids, vec![work.clone()]);
    assert_eq!(row(&core, &b).inherited_tag_ids, vec![work.clone()]);
    assert!(row(&core, &a).tag_ids.is_empty());
    assert_eq!(
        page(&core, system(View::Anytime), Some(&work)),
        vec!["写周报", "开会"]
    );
    assert!(!page(&core, system(View::Anytime), Some(&work)).contains(&row(&core, &other).title));
}

#[test]
fn moving_a_to_do_out_of_the_area_drops_the_inherited_tag() {
    let c = club();
    move_to(&c.core, &[&c.in_area], ListTarget::NoList);
    assert!(row(&c.core, &c.in_area).inherited_tag_ids.is_empty());
    // 项目移到另一个领域：项目里的任务跟着换继承来源。
    let other = area(&c.core, "家");
    move_to(&c.core, &[&c.project], ListTarget::Area(other.clone()));
    assert_eq!(row(&c.core, &c.project).area_id.as_deref(), Some(&*other));
    assert!(row(&c.core, &c.in_project).inherited_tag_ids.is_empty());
    assert!(row(&c.core, &c.under_heading).inherited_tag_ids.is_empty());
    undo(&c.core);
    assert_eq!(
        row(&c.core, &c.in_project).inherited_tag_ids,
        vec![c.club.clone()]
    );
}

#[test]
fn tagging_an_area_tells_the_views_of_its_to_dos() {
    let c = club();
    let seen = record(&c.core);
    let work = tag(&c.core, "工作");
    seen.lock().unwrap().clear();
    set_tags(&c.core, &[&c.area], &[&work], &[]);
    let change = seen.lock().unwrap().last().cloned().unwrap();
    assert!(change.views.contains(&View::Today), "{change:?}");
    assert!(change.views.contains(&View::Anytime), "{change:?}");
    assert!(change.lists.contains(&ListKey::Area(c.area.clone())));
    assert!(change.lists.contains(&ListKey::Project(c.project.clone())));
    // 撤销也一样。
    seen.lock().unwrap().clear();
    undo(&c.core);
    let change = seen.lock().unwrap().last().cloned().unwrap();
    assert!(change.views.contains(&View::Today), "{change:?}");
    assert!(change.lists.contains(&ListKey::Area(c.area.clone())));
}

#[test]
fn search_results_filter_by_inherited_tags() {
    let c = club();
    anytime(&c.core, "写作业");
    // Things：在快速查找输入「写」、继续搜索，再按标签筛选。
    let all = c.core.search_page("写", SearchScope::Full, &[]).unwrap();
    assert_eq!(all.tags, vec![c.club.clone()]);
    assert_eq!(all.hits.len(), 2);
    let only = c
        .core
        .search_page("写", SearchScope::Full, std::slice::from_ref(&c.club))
        .unwrap();
    let titles: Vec<&str> = only.hits.iter().map(|h| h.title.as_str()).collect();
    assert_eq!(titles, vec!["写照片说明"]);
}

// MARK: 今天按领域和项目分组

/// (分组, 行标题)：分组写成 "" / "evening" / "area:名字" / "project:名字"，今晚的分组前面加 "evening/"。
fn today_shape(core: &errand_core::Core) -> Vec<(String, Vec<String>)> {
    core.view(&ViewKey::System(View::Today))
        .unwrap()
        .sections
        .into_iter()
        .map(|s| {
            let name = match s.kind {
                SectionKind::Plain => String::new(),
                SectionKind::Evening => "evening".into(),
                SectionKind::Container {
                    kind,
                    title,
                    evening,
                    ..
                } => format!(
                    "{}{}:{title}",
                    if evening { "evening/" } else { "" },
                    if kind == ContainerKind::Area {
                        "area"
                    } else {
                        "project"
                    }
                ),
                other => panic!("unexpected {other:?}"),
            };
            (name, s.rows.into_iter().map(|r| r.title).collect())
        })
        .collect()
}

fn g(name: &str, rows: &[&str]) -> (String, Vec<String>) {
    (name.into(), rows.iter().map(|s| s.to_string()).collect())
}

#[test]
fn today_groups_by_area_and_project_when_the_setting_is_on() {
    let c = club();
    let home = area(&c.core, "家");
    let bills = new_in(&c.core, "交电费", CreateTarget::Area(home.clone()));
    let night = new_in(&c.core, "洗照片", CreateTarget::Project(c.project.clone()));
    let tv = anytime(&c.core, "看电影");
    set_when(&c.core, &[&bills], WhenInput::Today);
    set_when(&c.core, &[&night, &tv], WhenInput::Evening);

    // 默认关：一个平的列表，行上有所属的灰字。
    assert!(!c.core.group_today().unwrap());
    let flat = today_shape(&c.core);
    assert_eq!(flat[0].0, "");
    assert_eq!(flat[0].1.len(), 5);
    assert_eq!(
        row(&c.core, &c.in_area).container_title.as_deref(),
        Some("摄影社")
    );

    c.core.set_group_today(true).unwrap();
    assert!(c.core.group_today().unwrap());
    assert_eq!(
        today_shape(&c.core),
        vec![
            // 不属于领域或项目的在最前面；分组按侧边栏顺序：领域，紧跟它的项目。
            g("", &["倒垃圾"]),
            g("area:摄影社", &["订场地"]),
            g("project:学生展览", &["写照片说明", "借展板"]),
            g("area:家", &["交电费"]),
            g("evening", &["看电影"]),
            g("evening/project:学生展览", &["洗照片"]),
        ]
    );
    // 分组标题就是所属：行上不再有灰字。
    let sections = c.core.view(&ViewKey::System(View::Today)).unwrap().sections;
    assert!(sections
        .iter()
        .flat_map(|s| s.rows.iter())
        .all(|r| r.container_title.is_none()));
    // 分组带着领域、项目的 ID：点标题打开那个列表。
    assert!(sections.iter().any(|s| matches!(&s.kind,
        SectionKind::Container { kind: ContainerKind::Area, id, .. } if *id == c.area)));

    // 标签筛选照样生效，空的分组不出现。
    assert_eq!(
        page(&c.core, system(View::Today), Some(&c.club)),
        vec!["订场地", "写照片说明", "借展板", "洗照片"]
    );

    c.core.set_group_today(false).unwrap();
    assert_eq!(today_shape(&c.core)[0].1.len(), 5);
}

#[test]
fn grouped_today_keeps_the_today_order_inside_each_group() {
    let c = club();
    let second = new_in(&c.core, "印海报", CreateTarget::Area(c.area.clone()));
    set_when(&c.core, &[&second], WhenInput::Today);
    c.core.set_group_today(true).unwrap();
    assert_eq!(
        today_shape(&c.core)[1],
        g("area:摄影社", &["订场地", "印海报"])
    );
    // 组内拖动：界面只给组内的一个邻居（放在它前面），今天的顺序随之改变。
    run(
        &c.core,
        Command::Reorder {
            ids: vec![second.clone()],
            list: errand_core::OrderList::Today,
            after: None,
            before: Some(c.in_area.clone()),
        },
    );
    assert_eq!(
        today_shape(&c.core)[1],
        g("area:摄影社", &["印海报", "订场地"])
    );
}

#[test]
fn the_grouping_setting_survives_reopening_the_library() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("lib.sqlite");
    {
        let core = errand_core::Core::open(&path, errand_core::ManualClock::new(D)).unwrap();
        core.set_group_today(true).unwrap();
    }
    let core = errand_core::Core::open(&path, errand_core::ManualClock::new(D)).unwrap();
    assert!(core.group_today().unwrap());
}
