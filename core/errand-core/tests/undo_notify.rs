//! N76：撤销、重做的通知要带上正向命令带的列表。
//!
//! 分组标题长在项目页里、领域的名字和顺序显示在别的列表里：只通知它们自己，打开着的那一页不会更新。

mod support;

use std::collections::BTreeSet;

use errand_core::{ChangeSet, Command, Core, CreateTarget, ListKey, ListTarget, Remaining, View};
use support::*;

fn redo(core: &Core) -> errand_core::Outcome {
    run(core, Command::Redo)
}

/// 两个分组「一」「二」的项目；分组里没有任务，通知里的项目只能来自分组标题自己。
fn grouped() -> (Core, String, String, String) {
    let (core, _) = core();
    let p = project(&core, "装修");
    let one = heading(&core, &p, "一");
    let two = heading(&core, &p, "二");
    (core, p, one, two)
}

fn has(change: &ChangeSet, lists: &[ListKey]) {
    for l in lists {
        assert!(change.lists.contains(l), "missing {l:?}: {change:?}");
    }
}

/// 执行、撤销、重做三次通知里都有这些列表。
fn every_step_names(core: &Core, command: Command, lists: &[ListKey]) {
    has(run(core, command).change(), lists);
    has(undo(core).change(), lists);
    has(redo(core).change(), lists);
    has(undo(core).change(), lists);
}

#[test]
fn undoing_a_heading_move_names_its_project() {
    let (core, p, one, two) = grouped();
    every_step_names(
        &core,
        Command::ReorderHeading {
            id: one.clone(),
            after: Some(two),
            before: None,
        },
        &[ListKey::Project(p), ListKey::Heading(one)],
    );
}

#[test]
fn undoing_a_heading_rename_names_its_project() {
    let (core, p, one, _) = grouped();
    every_step_names(
        &core,
        Command::RenameHeading {
            id: one.clone(),
            title: "拆旧".into(),
        },
        &[ListKey::Project(p), ListKey::Heading(one)],
    );
}

#[test]
fn undoing_a_heading_archive_names_its_project() {
    let (core, p, one, _) = grouped();
    every_step_names(
        &core,
        Command::ArchiveHeading {
            id: one.clone(),
            remaining: None,
        },
        &[ListKey::Project(p), ListKey::Heading(one)],
    );
}

#[test]
fn undoing_a_heading_restore_names_its_project() {
    let (core, p, one, _) = grouped();
    run(
        &core,
        Command::ArchiveHeading {
            id: one.clone(),
            remaining: None,
        },
    );
    every_step_names(
        &core,
        Command::RestoreHeading { id: one.clone() },
        &[ListKey::Project(p), ListKey::Heading(one)],
    );
}

/// 新建的分组标题撤销后那一行就没了（项目只能在还原前取），重做时还原前还没有（只能在还原后取）。
#[test]
fn undoing_a_new_heading_names_its_project_both_ways() {
    let (core, _) = core();
    let p = project(&core, "装修");
    let h = heading(&core, &p, "一");
    let lists = [ListKey::Project(p), ListKey::Heading(h)];
    has(undo(&core).change(), &lists);
    has(redo(&core).change(), &lists);
}

/// 移到另一个项目：离开的和进去的两个项目页都要更新。分组是空的，没有任务替它带上项目。
#[test]
fn undoing_a_heading_move_to_another_project_names_both_projects() {
    let (core, p, one, _) = grouped();
    let q = project(&core, "搬家");
    every_step_names(
        &core,
        Command::MoveHeading {
            id: one.clone(),
            project: q.clone(),
        },
        &[
            ListKey::Project(p),
            ListKey::Project(q),
            ListKey::Heading(one),
        ],
    );
}

/// 归档时连带关闭任务：项目在通知里只出现一次，任务所在的视图也在。
#[test]
fn undoing_an_archive_with_open_to_dos_names_everything_once() {
    let (core, p, one, _) = grouped();
    let t = new_in(&core, "砸墙", CreateTarget::Heading(one.clone()));
    let out = run(
        &core,
        Command::ArchiveHeading {
            id: one.clone(),
            remaining: Some(Remaining::CompleteAll),
        },
    );
    let forward = out.change().clone();
    assert!(forward.ids.contains(&t));
    let back = undo(&core).change().clone();
    assert_eq!(back.lists, forward.lists);
    assert_eq!(back.views, forward.views);
    assert_eq!(
        back.lists,
        vec![ListKey::Project(p), ListKey::Heading(one)],
        "sorted, no duplicates"
    );
}

/// 领域「家」里有今天的任务和一个项目（里面有一条任务）；另有领域「工作」。
struct Home {
    core: Core,
    home: String,
    work: String,
    project: String,
}

fn home() -> Home {
    let (core, _) = core();
    let work = area(&core, "工作");
    let home = area(&core, "家");
    let project = project(&core, "装修");
    move_to(&core, &[&project], ListTarget::Area(home.clone()));
    new_in(&core, "买瓷砖", CreateTarget::Project(project.clone()));
    let today = new_in(&core, "买菜", CreateTarget::Area(home.clone()));
    on(&core, &[&today], D);
    Home {
        core,
        home,
        work,
        project,
    }
}

/// 撤销、重做的通知至少覆盖正向命令的视图和列表。
fn covers_forward(core: &Core, command: Command) -> ChangeSet {
    let set = |c: &ChangeSet| -> (BTreeSet<String>, BTreeSet<ListKey>) {
        (
            c.views.iter().map(|v| format!("{v:?}")).collect(),
            c.lists.iter().cloned().collect(),
        )
    };
    let forward = run(core, command).change().clone();
    let (views, lists) = set(&forward);
    for (step, change) in [
        ("undo", undo(core).change().clone()),
        ("redo", redo(core).change().clone()),
        ("undo again", undo(core).change().clone()),
    ] {
        let (v, l) = set(&change);
        assert!(
            v.is_superset(&views) && l.is_superset(&lists),
            "{step} misses something\nforward {forward:?}\n{step} {change:?}"
        );
    }
    forward
}

/// 领域名显示在聚合列表的灰字里：改名会通知里面的项所在的视图，撤销也要。
#[test]
fn undoing_an_area_rename_reaches_the_same_lists() {
    let h = home();
    let forward = covers_forward(
        &h.core,
        Command::RenameArea {
            id: h.home.clone(),
            title: "家里".into(),
        },
    );
    assert!(forward.views.contains(&View::Today), "{forward:?}");
    has(
        &forward,
        &[ListKey::Area(h.home), ListKey::Project(h.project)],
    );
}

/// 领域的顺序决定随时、今天的分组顺序。
#[test]
fn undoing_an_area_reorder_reaches_the_same_lists() {
    let h = home();
    let forward = covers_forward(
        &h.core,
        Command::ReorderArea {
            id: h.home.clone(),
            after: None,
            before: Some(h.work.clone()),
        },
    );
    assert!(forward.views.contains(&View::Anytime), "{forward:?}");
}

#[test]
fn undoing_an_area_delete_reaches_the_same_lists() {
    let h = home();
    covers_forward(&h.core, Command::DeleteArea { id: h.home.clone() });
}

/// 第一次给领域打标签会新建关系行：重做前那一行还不存在，所属领域只能在还原后取。
#[test]
fn redoing_an_area_tag_reaches_the_same_lists() {
    let h = home();
    let tag = run(
        &h.core,
        Command::CreateTag {
            title: "重要".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    let forward = covers_forward(
        &h.core,
        Command::SetTags {
            ids: vec![h.home.clone()],
            add: vec![tag],
            remove: vec![],
        },
    );
    assert!(forward.views.contains(&View::Today), "{forward:?}");
}

/// 侧边栏里把项目拖进另一个领域：离开的和进去的领域都要通知。
#[test]
fn undoing_a_project_move_between_areas_names_both_areas() {
    let h = home();
    every_step_names(
        &h.core,
        Command::ReorderProject {
            id: h.project.clone(),
            area: Some(h.work.clone()),
            after: None,
            before: None,
        },
        &[
            ListKey::Area(h.home),
            ListKey::Area(h.work),
            ListKey::Project(h.project),
        ],
    );
}

/// 新建的领域撤销后那一行就没了，重做前还没有：和新建分组标题一样，前后各取一次。
#[test]
fn undoing_a_new_area_names_it_both_ways() {
    let (core, _) = core();
    covers_forward(
        &core,
        Command::CreateArea {
            title: "家".into()
        },
    );
}

/// 其余会改 `headings` 的命令：转换为项目、复制、在某个位置新建。
#[test]
fn undoing_other_heading_commands_reaches_the_same_lists() {
    let (core, p, one, two) = grouped();
    for command in [
        Command::ConvertHeading { id: one.clone() },
        Command::Duplicate {
            ids: vec![one.clone()],
        },
        Command::CreateHeadingAt {
            project: p.clone(),
            title: "中间".into(),
            before: Some(two.clone()),
            ids: vec![],
        },
    ] {
        let forward = covers_forward(&core, command);
        has(&forward, &[ListKey::Project(p.clone())]);
    }
}
