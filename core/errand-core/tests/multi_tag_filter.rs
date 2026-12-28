//! N44：Open List 的 Filter by Tags 传多个标签（Things 文章 2803581「Filter a list by tag」：
//! 「You can also filter by more than one tag at a time. Simply hold down ⌘ Cmd as you click more
//! tags – you will then see any items in the list that contain **all** the tags you've selected.」
//! iOS 那段同样写「to-dos that contain **all** of the tags」；快捷键文章 2785159：
//! 「Filter by multiple tags ⌘ Cmd + click tags」）。所以是**交集（AND）**，不是并集。
//! - 一个标签时和以前一模一样（含子标签：按父标签筛选也算子标签的项）。
//! - 多个标签：每个标签各自展开成「它和它的子标签」，行要每一组里都命中一个。
//! - 继承的标签（领域、项目的）照样算。
//! - 筛选条还是筛选前那一页出现过的标签，不随筛选变窄。
//! - 空数组＝不筛选。重复的标签只算一次。

mod support;

use errand_core::{Command, Core, CreateTarget, ListQuery, PageKey, View, ViewKey};
use support::*;

fn tag(core: &Core, title: &str, parent: Option<&str>) -> String {
    run(
        core,
        Command::CreateTag {
            title: title.into(),
            parent: parent.map(Into::into),
        },
    )
    .created_id()
    .unwrap()
}

fn set_tags(core: &Core, list: &[&String], add: &[&String]) {
    run(
        core,
        Command::SetTags {
            ids: ids(list),
            add: ids(add),
            remove: vec![],
        },
    );
}

fn page(core: &Core, key: PageKey, tags: &[&String]) -> errand_core::ListPage {
    core.list_page(&ListQuery {
        key,
        tags: ids(tags),
        hide_later: false,
    })
    .unwrap()
}

fn titles(page: &errand_core::ListPage) -> Vec<String> {
    page.rows().map(|r| r.title.clone()).collect()
}

/// 收件箱里四个任务：两个标签都有的、只有甲的、只有乙的、都没有的。
fn library() -> (Core, String, String, Vec<String>) {
    let (core, _) = core();
    let a = tag(&core, "甲", None);
    let b = tag(&core, "乙", None);
    let both = inbox_todo(&core, "都有");
    let only_a = inbox_todo(&core, "只有甲");
    let only_b = inbox_todo(&core, "只有乙");
    let none = inbox_todo(&core, "都没有");
    set_tags(&core, &[&both], &[&a, &b]);
    set_tags(&core, &[&only_a], &[&a]);
    set_tags(&core, &[&only_b], &[&b]);
    (core, a, b, vec![both, only_a, only_b, none])
}

#[test]
fn two_tags_keep_only_rows_that_have_both() {
    let (core, a, b, _) = library();
    let key = PageKey::View(ViewKey::System(View::Inbox));
    assert_eq!(
        titles(&page(&core, key.clone(), &[])),
        ["都有", "只有甲", "只有乙", "都没有"]
    );
    assert_eq!(titles(&page(&core, key.clone(), &[&a])), ["都有", "只有甲"]);
    assert_eq!(titles(&page(&core, key.clone(), &[&b])), ["都有", "只有乙"]);
    assert_eq!(
        titles(&page(&core, key, &[&a, &b])),
        ["都有"],
        "AND, not OR: only the row with both tags survives"
    );
}

#[test]
fn one_tag_and_a_repeated_tag_behave_exactly_as_before() {
    let (core, a, b, _) = library();
    let key = PageKey::View(ViewKey::System(View::Inbox));
    assert_eq!(
        titles(&page(&core, key.clone(), &[&a, &a])),
        titles(&page(&core, key.clone(), &[&a])),
        "the same tag twice is still one filter"
    );
    assert_eq!(
        titles(&page(&core, key.clone(), &[&a, &b])),
        titles(&page(&core, key, &[&b, &a])),
        "order does not matter"
    );
}

#[test]
fn each_tag_still_covers_its_children() {
    let (core, _) = core();
    let work = tag(&core, "工作", None);
    let mail = tag(&core, "邮件", Some(&work));
    let urgent = tag(&core, "紧急", None);
    let answer = inbox_todo(&core, "回邮件");
    let report = inbox_todo(&core, "写周报");
    let urgent_mail = inbox_todo(&core, "紧急邮件");
    set_tags(&core, &[&answer], &[&mail]);
    set_tags(&core, &[&report], &[&work]);
    set_tags(&core, &[&urgent_mail], &[&mail, &urgent]);
    let key = PageKey::View(ViewKey::System(View::Inbox));
    assert_eq!(
        titles(&page(&core, key.clone(), &[&work])),
        ["回邮件", "写周报", "紧急邮件"],
        "a parent tag still includes its child's rows"
    );
    assert_eq!(
        titles(&page(&core, key, &[&work, &urgent])),
        ["紧急邮件"],
        "work matches through its child mail, and the row also has urgent"
    );
}

#[test]
fn inherited_tags_count_in_every_group() {
    let (core, _) = core();
    let club = tag(&core, "社团", None);
    let urgent = tag(&core, "紧急", None);
    let area = area(&core, "摄影社");
    run(
        &core,
        Command::SetTags {
            ids: vec![area.clone()],
            add: vec![club.clone()],
            remove: vec![],
        },
    );
    let p = run(
        &core,
        Command::CreateProject {
            title: "学生展览".into(),
            notes: String::new(),
            area: Some(area.clone()),
        },
    )
    .created_id()
    .unwrap();
    let _plain = new_in(&core, "订场地", CreateTarget::Project(p.clone()));
    let marked = new_in(&core, "写说明", CreateTarget::Project(p.clone()));
    set_tags(&core, &[&marked], &[&urgent]);
    let project_key = PageKey::View(ViewKey::List(errand_core::ListKey::Project(p.clone())));
    assert_eq!(
        titles(&page(&core, project_key.clone(), &[&club])),
        ["订场地", "写说明"],
        "both inherit the area's tag"
    );
    assert_eq!(
        titles(&page(&core, project_key, &[&club, &urgent])),
        ["写说明"],
        "inherited club AND own urgent"
    );
}

#[test]
fn the_filter_bar_still_lists_the_tags_of_the_unfiltered_page() {
    let (core, a, b, _) = library();
    let key = PageKey::View(ViewKey::System(View::Inbox));
    let filtered = page(&core, key.clone(), &[&a, &b]);
    assert_eq!(filtered.tags, vec![a.clone(), b.clone()]);
    assert_eq!(page(&core, key, &[]).tags, filtered.tags);
}

#[test]
fn a_tag_that_matches_nothing_empties_the_page() {
    let (core, a, _, _) = library();
    let empty = tag(&core, "丙", None);
    let key = PageKey::View(ViewKey::System(View::Inbox));
    assert!(titles(&page(&core, key, &[&a, &empty])).is_empty());
}

#[test]
fn the_tag_page_and_the_search_page_take_several_tags_too() {
    let (core, a, b, _) = library();
    let tagged = page(&core, PageKey::Tag(a.clone()), &[&b]);
    assert_eq!(
        titles(&tagged),
        ["都有"],
        "the app-wide tag page filters by the second tag as well"
    );

    let hits = core
        .search_page("都有", errand_core::SearchScope::Full, &[])
        .unwrap();
    assert_eq!(hits.hits.len(), 1);
    let both = core
        .search_page(
            "有",
            errand_core::SearchScope::Full,
            &[a.clone(), b.clone()],
        )
        .unwrap();
    assert_eq!(
        both.hits
            .iter()
            .map(|h| h.title.clone())
            .collect::<Vec<_>>(),
        ["都有"],
        "continue-search results filter by all the tags too"
    );
}

/// 交集里的一个标签不在了（删掉的标签）：这一组谁也命中不了，整页空。
/// 以前只有一个筛选标签时，不认识的标签等于不筛选；交集里那样会让 [甲, 不存在] 退化成 [甲]。
#[test]
fn a_tag_that_no_longer_exists_matches_nothing() {
    let (core, a, _, _) = library();
    let key = PageKey::View(ViewKey::System(View::Inbox));
    let page = core
        .list_page(&ListQuery {
            key,
            tags: vec![a, "no-such-tag".into()],
            hide_later: false,
        })
        .unwrap();
    assert!(page.rows().next().is_none());
}
