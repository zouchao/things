//! N6：在侧边栏里拖动排序领域和项目（Things 3）。
//! - 领域（article 2803582「Drag lists」：「When dragging an Area, every Project inside of it will move with it」）：
//!   `area.reorder` 只改领域的 `sort_order`，它的项目跟着领域走。
//! - 项目（Mac 1.4 发行说明：「Projects belonging to different Areas can now be arbitrarily reordered in the sidebar」）：
//!   `project.reorder` 在一个领域（或不属于领域的那一组）里排序；`area` 和项目现在的领域不同时，
//!   同一个命令里先移进那个领域再排序，一次撤销。
//! - 邻居是界面上看到的相邻两项（同 `heading.reorder`）；不在这一组或不相邻说明视图过期，返回冲突。

mod support;

use errand_core::{Command, ErrorCode, ListKey, ListTarget, View};
use support::*;

fn reorder_area(core: &errand_core::Core, id: &str, after: Option<&str>, before: Option<&str>) {
    run(
        core,
        Command::ReorderArea {
            id: id.into(),
            after: after.map(Into::into),
            before: before.map(Into::into),
        },
    );
}

fn reorder_project(
    core: &errand_core::Core,
    id: &str,
    area: Option<&str>,
    after: Option<&str>,
    before: Option<&str>,
) -> errand_core::Outcome {
    run(
        core,
        Command::ReorderProject {
            id: id.into(),
            area: area.map(Into::into),
            after: after.map(Into::into),
            before: before.map(Into::into),
        },
    )
}

fn area_titles(core: &errand_core::Core) -> Vec<String> {
    core.sidebar()
        .unwrap()
        .areas
        .into_iter()
        .map(|a| a.title)
        .collect()
}

/// 侧边栏里这一组（`None`：不属于领域的项目）的项目标题，按显示顺序。
fn projects_in(core: &errand_core::Core, area: Option<&str>) -> Vec<String> {
    core.sidebar()
        .unwrap()
        .projects
        .into_iter()
        .filter(|p| p.area_id.as_deref() == area)
        .map(|p| p.title)
        .collect()
}

fn project_in(core: &errand_core::Core, title: &str, area: &str) -> String {
    let p = project(core, title);
    move_to(core, &[&p], ListTarget::Area(area.into()));
    p
}

#[test]
fn areas_reorder_between_neighbours_and_keep_their_projects() {
    let (core, _) = core();
    let work = area(&core, "工作");
    let home = area(&core, "家");
    let hobby = area(&core, "爱好");
    let p = project_in(&core, "装修", &home);
    reorder_area(&core, &hobby, None, Some(&work));
    assert_eq!(area_titles(&core), vec!["爱好", "工作", "家"]);
    reorder_area(&core, &hobby, Some(&work), Some(&home));
    assert_eq!(area_titles(&core), vec!["工作", "爱好", "家"]);
    reorder_area(&core, &work, Some(&home), None);
    assert_eq!(area_titles(&core), vec!["爱好", "家", "工作"]);
    // 项目跟着领域走：归属不变。
    assert_eq!(projects_in(&core, Some(&home)), vec!["装修"]);
    assert_eq!(row(&core, &p).area_id.as_deref(), Some(home.as_str()));
    assert_eq!(core.history().undo_label(), Some("area.reorder"));
}

#[test]
fn area_order_drives_grouped_lists_too() {
    let (core, _) = core();
    let work = area(&core, "工作");
    let home = area(&core, "家");
    let a = new_in(
        &core,
        "写周报",
        errand_core::CreateTarget::Area(work.clone()),
    );
    let b = new_in(&core, "买菜", errand_core::CreateTarget::Area(home.clone()));
    let seen = record(&core);
    reorder_area(&core, &home, None, Some(&work));
    let anytime = titles(&core, &errand_core::ViewKey::System(View::Anytime));
    assert_eq!(anytime, vec!["买菜", "写周报"], "{a} {b}");
    // 分组的随时（和今天）跟着变：通知里有这两个领域和它们任务所在的视图。
    let change = seen.lock().unwrap().last().cloned().unwrap();
    assert!(change.lists.contains(&ListKey::Area(home.clone())));
    assert!(change.views.contains(&View::Anytime), "{change:?}");
}

#[test]
fn projects_reorder_within_their_area_and_among_loose_projects() {
    let (core, _) = core();
    let a = area(&core, "工作");
    let p1 = project_in(&core, "周报", &a);
    let p2 = project_in(&core, "入职", &a);
    let p3 = project_in(&core, "年会", &a);
    reorder_project(&core, &p3, Some(&a), Some(&p1), Some(&p2));
    assert_eq!(projects_in(&core, Some(&a)), vec!["周报", "年会", "入职"]);
    reorder_project(&core, &p1, Some(&a), Some(&p2), None);
    assert_eq!(projects_in(&core, Some(&a)), vec!["年会", "入职", "周报"]);

    let l1 = project(&core, "搬家");
    let l2 = project(&core, "旅行");
    reorder_project(&core, &l2, None, None, Some(&l1));
    assert_eq!(projects_in(&core, None), vec!["旅行", "搬家"]);
    assert_eq!(core.history().undo_label(), Some("project.reorder"));
}

#[test]
fn a_project_moves_into_another_area_at_a_position_in_one_undo_step() {
    let (core, _) = core();
    let work = area(&core, "工作");
    let home = area(&core, "家");
    let p = project_in(&core, "周报", &work);
    let h1 = project_in(&core, "装修", &home);
    let h2 = project_in(&core, "买车", &home);
    let todo = new_in(
        &core,
        "列清单",
        errand_core::CreateTarget::Project(p.clone()),
    );
    let seen = record(&core);
    let out = reorder_project(&core, &p, Some(&home), Some(&h1), Some(&h2));
    assert_eq!(
        projects_in(&core, Some(&home)),
        vec!["装修", "周报", "买车"]
    );
    assert!(projects_in(&core, Some(&work)).is_empty());
    // 项目里的任务跟着项目走，显示的领域名跟着变。
    assert_eq!(row(&core, &todo).project_id.as_deref(), Some(p.as_str()));
    assert!(out.change().lists.contains(&ListKey::Area(home.clone())));
    assert!(out.change().lists.contains(&ListKey::Area(work.clone())));
    assert_eq!(seen.lock().unwrap().len(), 1);

    undo(&core);
    assert_eq!(projects_in(&core, Some(&work)), vec!["周报"]);
    assert_eq!(projects_in(&core, Some(&home)), vec!["装修", "买车"]);

    // 拿出领域：`area` 为 None。
    reorder_project(&core, &h2, None, None, None);
    assert_eq!(projects_in(&core, None), vec!["买车"]);
    assert_eq!(projects_in(&core, Some(&home)), vec!["装修"]);
}

#[test]
fn undo_restores_the_area_and_project_order() {
    let (core, _) = core();
    let a = area(&core, "工作");
    let b = area(&core, "家");
    let p1 = project_in(&core, "周报", &a);
    let p2 = project_in(&core, "入职", &a);
    reorder_area(&core, &b, None, Some(&a));
    reorder_project(&core, &p2, Some(&a), None, Some(&p1));
    assert_eq!(area_titles(&core), vec!["家", "工作"]);
    assert_eq!(projects_in(&core, Some(&a)), vec!["入职", "周报"]);
    undo(&core);
    assert_eq!(projects_in(&core, Some(&a)), vec!["周报", "入职"]);
    undo(&core);
    assert_eq!(area_titles(&core), vec!["工作", "家"]);
    run(&core, Command::Redo);
    assert_eq!(area_titles(&core), vec!["家", "工作"]);
}

#[test]
fn stale_neighbours_are_a_conflict_and_bad_ids_are_refused() {
    let (core, _) = core();
    let a = area(&core, "工作");
    let b = area(&core, "家");
    let c = area(&core, "爱好");
    let p1 = project_in(&core, "周报", &a);
    let p2 = project_in(&core, "入职", &a);
    let loose = project(&core, "搬家");
    let todo = anytime(&core, "买菜");
    let err = |c: Command| core.execute(c).unwrap_err().code();

    // 不相邻的两项、自己做邻居、别的组的项目做邻居。
    let cmd = |id: &str, after: Option<&str>, before: Option<&str>| Command::ReorderArea {
        id: id.into(),
        after: after.map(Into::into),
        before: before.map(Into::into),
    };
    assert_eq!(err(cmd(&c, Some(&a), Some(&c))), ErrorCode::InvalidArgument);
    assert_eq!(err(cmd(&c, Some(&b), Some(&a))), ErrorCode::Conflict);
    assert_eq!(err(cmd("nope", None, None)), ErrorCode::NotFound);
    let proj = |id: &str, area: Option<&str>, after: Option<&str>| Command::ReorderProject {
        id: id.into(),
        area: area.map(Into::into),
        after: after.map(Into::into),
        before: None,
    };
    assert_eq!(err(proj(&p1, Some(&a), Some(&loose))), ErrorCode::Conflict);
    assert_eq!(err(proj(&p1, Some("nope"), None)), ErrorCode::NotFound);
    assert_eq!(err(proj(&todo, None, None)), ErrorCode::InvalidArgument);
    // 失败的命令什么都不改。
    assert_eq!(projects_in(&core, Some(&a)), vec!["周报", "入职"]);
    assert_eq!(row(&core, &p2).area_id.as_deref(), Some(a.as_str()));
    // 放回原处：不改、不进撤销栈。
    assert!(core
        .execute(Command::ReorderArea {
            id: a.clone(),
            after: None,
            before: Some(b.clone()),
        })
        .unwrap()
        .unchanged());
}
