//! N44：Show Items 传多项时的「特殊列表」（Things 文章 9596775：「If you pass multiple items,
//! they will be shown together in a special list.」）。站点 282 页和发布说明里只有这一句，
//! 没有图、没有名字、没说能不能编辑——页面本身是 Errand 自己的设计（见 apps/macos/N44-REPORT.md）。
//! - 成员就是给定的那些 ID，按给定顺序，不重排、不去重以外的加工。
//! - 混 kinds：任务、笔记、项目在同一页。
//! - 空集合是空页；不存在的 ID 跳过；重复的 ID 只出现一次。
//! - 进了垃圾箱、入了日志的项照样列出来（成员是显式给的，不是查询算的）。
//! - 顶部照样有标签筛选条，交集筛选和别的列表一样。
//! - 这一页是临时的：窗口布局恢复时打不开，回到今天（window_state::can_show）。

mod support;

use errand_core::{
    Command, Core, CreateTarget, ListQuery, LogMode, ManualClock, PageKey, SectionKind, WhenInput,
};
use support::*;

fn items(core: &Core, ids: &[&String]) -> errand_core::ListPage {
    core.list_page(&ListQuery {
        key: PageKey::Items(ids.iter().map(|s| s.to_string()).collect()),
        tags: vec![],
        hide_later: false,
    })
    .unwrap()
}

fn titles(page: &errand_core::ListPage) -> Vec<String> {
    page.rows().map(|r| r.title.clone()).collect()
}

fn note(core: &Core, title: &str) -> String {
    let id = anytime(core, title);
    run(
        core,
        Command::ConvertToNote {
            ids: vec![id.clone()],
        },
    );
    id
}

#[test]
fn lists_exactly_the_given_items_in_the_given_order() {
    let (core, _) = core();
    let a = inbox_todo(&core, "甲");
    let b = anytime(&core, "乙");
    let c = new_in(&core, "丙", CreateTarget::Someday);
    let page = items(&core, &[&c, &a, &b]);
    assert_eq!(
        titles(&page),
        ["丙", "甲", "乙"],
        "the order the caller gave, not list order"
    );
    assert_eq!(page.sections.len(), 1);
    assert_eq!(
        page.sections[0].kind,
        SectionKind::Plain,
        "one flat group, like the tag page"
    );
    assert!(
        !page.rows().any(|r| r.title == "丁"),
        "nothing else leaks in"
    );
}

#[test]
fn mixed_kinds_share_the_page() {
    let (core, _) = core();
    let p = project(&core, "罗马度假");
    let todo = new_in(&core, "订机票", CreateTarget::Project(p.clone()));
    let n = note(&core, "打包清单");
    let page = items(&core, &[&p, &todo, &n]);
    assert_eq!(titles(&page), ["罗马度假", "订机票", "打包清单"]);
    let kinds: Vec<&str> = page.rows().map(|r| r.kind.as_str()).collect();
    assert_eq!(kinds, ["project", "todo", "note"]);
}

#[test]
fn an_empty_set_is_an_empty_page() {
    let (core, _) = core();
    inbox_todo(&core, "甲");
    let page = items(&core, &[]);
    assert!(page.rows().next().is_none());
    assert!(page.tags.is_empty());
    assert_eq!(page.hidden_later, 0);
}

#[test]
fn unknown_ids_are_skipped_and_repeats_collapse() {
    let (core, _) = core();
    let a = inbox_todo(&core, "甲");
    let b = inbox_todo(&core, "乙");
    let gone = "no-such-id".to_string();
    let page = items(&core, &[&a, &gone, &b, &a]);
    assert_eq!(
        titles(&page),
        ["甲", "乙"],
        "unknown skipped, the repeat kept once, first place wins"
    );
}

#[test]
fn trashed_and_logged_members_still_show() {
    let (core, _) = core();
    let a = inbox_todo(&core, "甲");
    let b = inbox_todo(&core, "乙");
    let c = inbox_todo(&core, "丙");
    complete(&core, &[&b]);
    core.set_log_mode(LogMode::Immediate).unwrap();
    complete(&core, &[&c]);
    delete(&core, &[&a]);
    let page = items(&core, &[&a, &b, &c]);
    assert_eq!(
        titles(&page),
        ["甲", "乙", "丙"],
        "an explicit set is not a membership query"
    );
    let rows: Vec<_> = page.rows().collect();
    assert!(rows[0].trashed);
    assert!(rows[2].logged);
}

#[test]
fn headings_and_areas_are_not_rows_and_are_left_out() {
    let (core, _) = core();
    let area = area(&core, "家庭");
    let p = project(&core, "罗马度假");
    let h = heading(&core, &p, "出发前");
    let todo = new_in(&core, "订机票", CreateTarget::Project(p.clone()));
    let page = items(&core, &[&area, &h, &todo]);
    assert_eq!(
        titles(&page),
        ["订机票"],
        "Errand has no area or heading rows"
    );
}

#[test]
fn the_page_has_a_tag_filter_bar_and_filters_by_all_tags() {
    let (core, _) = core();
    let run_tag = |title: &str| {
        run(
            &core,
            Command::CreateTag {
                title: title.into(),
                parent: None,
            },
        )
        .created_id()
        .unwrap()
    };
    let a = run_tag("甲");
    let b = run_tag("乙");
    let both = inbox_todo(&core, "都有");
    let one = inbox_todo(&core, "只有甲");
    run(
        &core,
        Command::SetTags {
            ids: vec![both.clone(), one.clone()],
            add: vec![a.clone()],
            remove: vec![],
        },
    );
    run(
        &core,
        Command::SetTags {
            ids: vec![both.clone()],
            add: vec![b.clone()],
            remove: vec![],
        },
    );
    let key = PageKey::Items(vec![both.clone(), one.clone()]);
    let all = core
        .list_page(&ListQuery {
            key: key.clone(),
            tags: vec![],
            hide_later: false,
        })
        .unwrap();
    assert_eq!(all.tags, vec![a.clone(), b.clone()]);
    let filtered = core
        .list_page(&ListQuery {
            key,
            tags: vec![a, b],
            hide_later: false,
        })
        .unwrap();
    assert_eq!(titles(&filtered), ["都有"]);
}

#[test]
fn hide_later_does_not_apply_to_an_explicit_set() {
    let (core, _) = core();
    let p = project(&core, "罗马度假");
    let later = new_in(&core, "以后再说", CreateTarget::Project(p.clone()));
    set_when(&core, &[&later], WhenInput::Someday);
    let page = core
        .list_page(&ListQuery {
            key: PageKey::Items(vec![later.clone()]),
            tags: vec![],
            hide_later: true,
        })
        .unwrap();
    assert_eq!(titles(&page), ["以后再说"]);
    assert_eq!(page.hidden_later, 0);
}

#[test]
fn one_item_is_still_revealed_in_its_own_list() {
    let (core, _) = core();
    let p = project(&core, "罗马度假");
    let todo = new_in(&core, "订机票", CreateTarget::Project(p.clone()));
    // 单项走的是 show?id=（定位到它所在的列表），不是特殊列表。
    let outcome = core.open_url(&format!("errand://show?id={todo}")).unwrap();
    assert_eq!(
        outcome,
        errand_core::quick_entry::UrlOutcome::ShowItem { id: todo.clone() }
    );
    assert_eq!(
        core.open_url(&format!("errand://show?id={p}")).unwrap(),
        errand_core::quick_entry::UrlOutcome::ShowItem { id: p.clone() }
    );
    let inbox = inbox_todo(&core, "买牛奶");
    assert_eq!(
        core.open_url(&format!("errand://show?id={inbox}")).unwrap(),
        errand_core::quick_entry::UrlOutcome::ShowItem { id: inbox }
    );
}

#[test]
fn a_link_with_several_ids_opens_the_special_list() {
    let (core, _) = core();
    let a = inbox_todo(&core, "甲");
    let b = anytime(&core, "乙");
    let outcome = core
        .open_url(&format!("errand://show?ids={a},{b}"))
        .unwrap();
    assert_eq!(
        outcome,
        errand_core::quick_entry::UrlOutcome::ShowView {
            view: format!("items:{a},{b}")
        }
    );
    assert!(
        core.open_url("errand://show?ids=").is_err(),
        "an empty set is not a list"
    );
    assert!(
        core.open_url("errand://show?ids=nope").is_err(),
        "unknown id"
    );
    assert!(
        core.open_url(&format!("errand://show?id={a}&ids={b}"))
            .is_err(),
        "id and ids are alternatives"
    );
}

#[test]
fn the_special_list_is_transient_and_a_window_restores_to_today() {
    let dir = std::env::temp_dir().join(format!("errand-n44-{}.sqlite", std::process::id()));
    let _ = std::fs::remove_file(&dir);
    let disk = Core::open(&dir, ManualClock::new(D)).unwrap();
    let id = new_in(&disk, "甲", CreateTarget::Inbox);
    let key = format!("items:{id}");
    disk.save_window_layout(&[errand_core::WindowState {
        view: key.clone(),
        x: 0.0,
        y: 0.0,
        width: 800.0,
        height: 600.0,
        screen: None,
        sidebar_hidden: false,
        sidebar_width: 220.0,
    }])
    .unwrap();
    let back = disk.window_layout().unwrap();
    assert_eq!(
        back[0].view, "today",
        "a transient set does not survive a relaunch"
    );
    drop(disk);
    let _ = std::fs::remove_file(&dir);
}
