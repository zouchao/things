//! 场景测试共用的小工具：建库、建任务、查一个任务出现在哪些系统视图。
#![allow(dead_code)]

use std::sync::{Arc, Mutex};

use daybook_core::{
    ChangeSet, Command, ContainerKind, Core, CreateTarget, ItemRow, ListTarget, ManualClock,
    NewTodo, SectionKind, View, ViewKey, WhenInput,
};

/// 默认本地日（ui-design.md §11：每例独立，默认 2026-12-18）。
pub const D: &str = "2026-12-18";

pub fn core() -> (Core, ManualClock) {
    let clock = ManualClock::new(D);
    let core = Core::open_in_memory(clock.clone()).unwrap();
    (core, clock)
}

pub fn run(core: &Core, command: Command) -> daybook_core::Outcome {
    let id = command.id();
    core.execute(command)
        .unwrap_or_else(|e| panic!("{id} failed: {e}"))
}

pub fn new_in(core: &Core, title: &str, target: CreateTarget) -> String {
    run(
        core,
        Command::Create(NewTodo {
            title: title.into(),
            target,
            ..NewTodo::default()
        }),
    )
    .created_id()
    .expect("created")
}

pub fn inbox_todo(core: &Core, title: &str) -> String {
    new_in(core, title, CreateTarget::Inbox)
}

pub fn anytime(core: &Core, title: &str) -> String {
    new_in(core, title, CreateTarget::Anytime)
}

pub fn project(core: &Core, title: &str) -> String {
    run(
        core,
        Command::CreateProject {
            title: title.into(),
            notes: String::new(),
            area: None,
        },
    )
    .created_id()
    .unwrap()
}

pub fn area(core: &Core, title: &str) -> String {
    run(
        core,
        Command::CreateArea {
            title: title.into(),
        },
    )
    .created_id()
    .unwrap()
}

pub fn heading(core: &Core, project: &str, title: &str) -> String {
    run(
        core,
        Command::CreateHeading {
            project: project.into(),
            title: title.into(),
        },
    )
    .created_id()
    .unwrap()
}

pub fn ids(list: &[&String]) -> Vec<String> {
    list.iter().map(|s| (*s).clone()).collect()
}

pub fn set_when(core: &Core, list: &[&String], when: WhenInput) {
    run(
        core,
        Command::SetWhen {
            ids: ids(list),
            when,
        },
    );
}

pub fn on(core: &Core, list: &[&String], day: &str) {
    set_when(core, list, WhenInput::On(day.into()));
}

pub fn deadline(core: &Core, list: &[&String], day: &str) {
    run(
        core,
        Command::SetDeadline {
            ids: ids(list),
            deadline: day.into(),
        },
    );
}

pub fn move_to(core: &Core, list: &[&String], to: ListTarget) {
    run(core, Command::Move { ids: ids(list), to });
}

pub fn complete(core: &Core, list: &[&String]) {
    run(core, Command::Complete { ids: ids(list) });
}

pub fn cancel(core: &Core, list: &[&String]) {
    run(core, Command::Cancel { ids: ids(list) });
}

pub fn delete(core: &Core, list: &[&String]) {
    run(core, Command::Delete { ids: ids(list) });
}

pub fn undo(core: &Core) -> daybook_core::Outcome {
    run(core, Command::Undo)
}

/// 任务出现在哪些系统视图：逐个真实查询，不看内部推导函数。
/// 随时、某天里有自己分组的项目不再是一行，由它的分组标题代表（F1）：也算出现。
pub fn views_of(core: &Core, id: &str) -> Vec<View> {
    View::ALL
        .into_iter()
        .filter(|v| {
            let result = core.view(&ViewKey::System(*v)).unwrap();
            result.rows().any(|r| r.id == id)
                || result.sections.iter().any(|s| {
                    matches!(&s.kind, SectionKind::Container { kind: ContainerKind::Project, id: p, .. } if p == id)
                })
        })
        .collect()
}

/// 一个视图里某行出现的次数（同一任务只能出现一行）。
pub fn occurrences(core: &Core, view: View, id: &str) -> usize {
    core.view(&ViewKey::System(view))
        .unwrap()
        .rows()
        .filter(|r| r.id == id)
        .count()
}

pub fn titles(core: &Core, key: &ViewKey) -> Vec<String> {
    core.view(key)
        .unwrap()
        .rows()
        .map(|r| r.title.clone())
        .collect()
}

pub fn row(core: &Core, id: &str) -> ItemRow {
    core.item(id).unwrap()
}

/// 记下之后每次通知。
pub fn record(core: &Core) -> Arc<Mutex<Vec<ChangeSet>>> {
    let seen: Arc<Mutex<Vec<ChangeSet>>> = Default::default();
    let sink = seen.clone();
    core.subscribe(Box::new(move |c| sink.lock().unwrap().push(c.clone())));
    seen
}

/// 设置提醒（`reminder.set`，C4）。
pub fn set_reminder(core: &Core, id: &str, time: &str) {
    run(
        core,
        Command::SetReminder {
            ids: vec![id.to_owned()],
            time: time.into(),
        },
    );
}
