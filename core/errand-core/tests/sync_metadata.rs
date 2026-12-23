//! 同步元数据（N10）：每张同步表的行都有 `created_at`、`updated_at`、`version`；
//! 真改了才递增 `version`、刷新 `updated_at`，没变的命令不动。软删除、撤销、重做、导入也一样。

use std::path::{Path, PathBuf};

use errand_core::{
    Command, Core, CreateTarget, ImportBatch, ImportProject, ImportTodo, ManualClock, NewTodo,
    RepeatMode, RepeatSpec, SYNCED_TABLES,
};
use rusqlite::Connection;

struct Lib {
    _dir: tempfile::TempDir,
    path: PathBuf,
    core: Core,
}

fn lib() -> Lib {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let core = Core::open(&path, ManualClock::new("2026-12-18")).unwrap();
    Lib {
        _dir: dir,
        path,
        core,
    }
}

impl Lib {
    fn run(&self, command: Command) -> Option<String> {
        let id = command.id();
        self.core
            .execute(command)
            .unwrap_or_else(|e| panic!("{id} failed: {e}"))
            .created_id()
    }

    fn raw(&self) -> Connection {
        Connection::open(&self.path).unwrap()
    }

    /// (created_at, updated_at, version)
    fn meta(&self, table: &str, id: &str) -> (i64, i64, i64) {
        meta_at(&self.path, table, id)
    }

    fn id_where(&self, table: &str, cond: &str) -> String {
        self.raw()
            .query_row(&format!("SELECT id FROM {table} WHERE {cond}"), [], |r| {
                r.get(0)
            })
            .unwrap_or_else(|e| panic!("{table} WHERE {cond}: {e}"))
    }
}

fn meta_at(path: &Path, table: &str, id: &str) -> (i64, i64, i64) {
    Connection::open(path)
        .unwrap()
        .query_row(
            &format!("SELECT created_at, updated_at, version FROM {table} WHERE id = ?1"),
            [id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .unwrap_or_else(|e| panic!("{table} {id}: {e}"))
}

/// 等时钟走过一毫秒，`updated_at` 的变化才看得出来。
fn tick() {
    std::thread::sleep(std::time::Duration::from_millis(2));
}

/// 改了：版本 +1、`updated_at` 变新、`created_at` 不变。
fn assert_bumped(before: (i64, i64, i64), after: (i64, i64, i64), what: &str) {
    assert_eq!(after.0, before.0, "{what}: created_at is set once");
    assert_eq!(after.2, before.2 + 1, "{what}: version goes up by one");
    assert!(after.1 > before.1, "{what}: updated_at moves forward");
}

fn todo(l: &Lib, title: &str) -> String {
    l.run(Command::Create(NewTodo {
        title: title.into(),
        target: CreateTarget::Anytime,
        ..NewTodo::default()
    }))
    .unwrap()
}

fn project(l: &Lib, title: &str) -> String {
    l.run(Command::CreateProject {
        title: title.into(),
        notes: String::new(),
        area: None,
    })
    .unwrap()
}

#[test]
fn new_rows_start_at_version_one_with_created_at() {
    let l = lib();
    let t = todo(&l, "任务");
    let m = l.meta("items", &t);
    assert_eq!(m.2, 1);
    assert_eq!(m.0, m.1, "created and updated together");
    assert!(m.0 > 1_700_000_000_000, "UTC milliseconds");
}

#[test]
fn every_synced_table_is_covered_by_these_tests() {
    // 新加一张同步表时，这里提醒补上它的版本测试。
    assert_eq!(
        SYNCED_TABLES,
        &[
            "areas",
            "items",
            "headings",
            "checklist_items",
            "tags",
            "item_tags",
            "area_tags",
            "repeat_rules",
            "skipped_occurrences",
        ]
    );
}

#[test]
fn areas_version_on_rename_and_delete_not_on_same_title() {
    let l = lib();
    let a = l
        .run(Command::CreateArea {
            title: "工作".into(),
        })
        .unwrap();
    let m0 = l.meta("areas", &a);
    tick();
    l.run(Command::RenameArea {
        id: a.clone(),
        title: "工作".into(),
    });
    assert_eq!(l.meta("areas", &a), m0, "same title is a no-op");
    l.run(Command::RenameArea {
        id: a.clone(),
        title: "公司".into(),
    });
    let m1 = l.meta("areas", &a);
    assert_bumped(m0, m1, "areas rename");
    tick();
    l.run(Command::DeleteArea { id: a.clone() });
    assert_bumped(m1, l.meta("areas", &a), "areas soft delete");
}

#[test]
fn items_version_on_edit_and_trash_not_on_repeat() {
    let l = lib();
    let t = todo(&l, "任务");
    let m0 = l.meta("items", &t);
    tick();
    l.run(Command::Edit {
        id: t.clone(),
        title: Some("任务".into()),
        notes: None,
    });
    assert_eq!(l.meta("items", &t), m0, "same title is a no-op");
    l.run(Command::Edit {
        id: t.clone(),
        title: Some("改过".into()),
        notes: None,
    });
    let m1 = l.meta("items", &t);
    assert_bumped(m0, m1, "items edit");
    tick();
    l.run(Command::Delete {
        ids: vec![t.clone()],
    });
    let m2 = l.meta("items", &t);
    assert_bumped(m1, m2, "items trash");
    tick();
    l.run(Command::Delete {
        ids: vec![t.clone()],
    });
    assert_eq!(l.meta("items", &t), m2, "trashing again is a no-op");
    tick();
    l.run(Command::EmptyTrash);
    assert_bumped(m2, l.meta("items", &t), "items tombstone");
}

#[test]
fn headings_version_on_rename_not_on_same_title() {
    let l = lib();
    let p = project(&l, "项目");
    let h = l
        .run(Command::CreateHeading {
            project: p.clone(),
            title: "阶段".into(),
        })
        .unwrap();
    let m0 = l.meta("headings", &h);
    assert_eq!(m0.2, 1);
    tick();
    l.run(Command::RenameHeading {
        id: h.clone(),
        title: "阶段".into(),
    });
    assert_eq!(l.meta("headings", &h), m0);
    l.run(Command::RenameHeading {
        id: h.clone(),
        title: "第二阶段".into(),
    });
    assert_bumped(m0, l.meta("headings", &h), "headings rename");
}

#[test]
fn checklist_version_on_edit_toggle_delete_not_on_same_title() {
    let l = lib();
    let t = todo(&l, "任务");
    l.run(Command::AddChecklist {
        item: t.clone(),
        after: None,
        titles: vec!["一".into()],
    });
    let c = l.id_where("checklist_items", "title = '一'");
    let m0 = l.meta("checklist_items", &c);
    assert_eq!(m0.2, 1);
    tick();
    l.run(Command::EditChecklist {
        id: c.clone(),
        title: "一".into(),
    });
    assert_eq!(l.meta("checklist_items", &c), m0);
    l.run(Command::EditChecklist {
        id: c.clone(),
        title: "壹".into(),
    });
    let m1 = l.meta("checklist_items", &c);
    assert_bumped(m0, m1, "checklist edit");
    tick();
    l.run(Command::ToggleChecklist { id: c.clone() });
    let m2 = l.meta("checklist_items", &c);
    assert_bumped(m1, m2, "checklist toggle");
    tick();
    l.run(Command::DeleteChecklist { id: c.clone() });
    assert_bumped(m2, l.meta("checklist_items", &c), "checklist soft delete");
}

#[test]
fn tags_version_on_rename_shortcut_delete_not_on_same_value() {
    let l = lib();
    let g = l
        .run(Command::CreateTag {
            title: "家".into(),
            parent: None,
        })
        .unwrap();
    let m0 = l.meta("tags", &g);
    tick();
    l.run(Command::RenameTag {
        id: g.clone(),
        title: "家".into(),
    });
    assert_eq!(l.meta("tags", &g), m0);
    l.run(Command::SetTagShortcut {
        id: g.clone(),
        shortcut: Some("h".into()),
    });
    let m1 = l.meta("tags", &g);
    assert_bumped(m0, m1, "tag shortcut");
    tick();
    l.run(Command::SetTagShortcut {
        id: g.clone(),
        shortcut: Some("h".into()),
    });
    assert_eq!(l.meta("tags", &g), m1);
    l.run(Command::DeleteTag { id: g.clone() });
    assert_bumped(m1, l.meta("tags", &g), "tag soft delete");
}

#[test]
fn item_tags_version_on_remove_and_readd_not_on_adding_twice() {
    let l = lib();
    let t = todo(&l, "任务");
    let g = l
        .run(Command::CreateTag {
            title: "家".into(),
            parent: None,
        })
        .unwrap();
    let tag = |add: bool| {
        l.run(Command::SetTags {
            ids: vec![t.clone()],
            add: if add { vec![g.clone()] } else { vec![] },
            remove: if add { vec![] } else { vec![g.clone()] },
        });
    };
    tag(true);
    let link = l.id_where("item_tags", "1");
    let m0 = l.meta("item_tags", &link);
    assert_eq!(m0.2, 1);
    tick();
    tag(true);
    assert_eq!(l.meta("item_tags", &link), m0, "already tagged");
    tag(false);
    let m1 = l.meta("item_tags", &link);
    assert_bumped(m0, m1, "item_tags remove");
    tick();
    tag(true);
    assert_bumped(m1, l.meta("item_tags", &link), "item_tags re-add");
}

#[test]
fn area_tags_version_on_remove_not_on_adding_twice() {
    let l = lib();
    let a = l
        .run(Command::CreateArea {
            title: "工作".into(),
        })
        .unwrap();
    let g = l
        .run(Command::CreateTag {
            title: "办公".into(),
            parent: None,
        })
        .unwrap();
    let tag = |add: bool| {
        l.run(Command::SetTags {
            ids: vec![a.clone()],
            add: if add { vec![g.clone()] } else { vec![] },
            remove: if add { vec![] } else { vec![g.clone()] },
        });
    };
    tag(true);
    let link = l.id_where("area_tags", "1");
    let m0 = l.meta("area_tags", &link);
    tick();
    tag(true);
    assert_eq!(l.meta("area_tags", &link), m0);
    tag(false);
    assert_bumped(m0, l.meta("area_tags", &link), "area_tags remove");
}

fn daily() -> RepeatSpec {
    RepeatSpec {
        mode: RepeatMode::Schedule,
        rrule: "FREQ=WEEKLY;BYDAY=MO".into(),
        anchor: None,
        lead_days: None,
        reminder_time: None,
    }
}

#[test]
fn repeat_rules_version_on_pause_not_on_pausing_twice() {
    let l = lib();
    let t = todo(&l, "周会");
    l.run(Command::SetRepeat {
        id: t.clone(),
        spec: daily(),
    });
    let r = l.id_where("repeat_rules", "1");
    let m0 = l.meta("repeat_rules", &r);
    tick();
    l.run(Command::PauseRepeat {
        ids: vec![t.clone()],
    });
    let m1 = l.meta("repeat_rules", &r);
    assert_eq!(m1.0, m0.0);
    assert!(m1.2 > m0.2, "pause bumps the rule");
    tick();
    l.run(Command::PauseRepeat {
        ids: vec![t.clone()],
    });
    assert_eq!(l.meta("repeat_rules", &r), m1, "already paused");
}

#[test]
fn skipped_occurrences_have_metadata_and_undo_redo_bump_them() {
    let l = lib();
    let t = todo(&l, "周会");
    l.run(Command::SetRepeat {
        id: t.clone(),
        spec: daily(),
    });
    l.run(Command::SkipOccurrence {
        id: t.clone(),
        date: "2026-12-21".into(),
    });
    let s = l.id_where("skipped_occurrences", "1");
    let m0 = l.meta("skipped_occurrences", &s);
    assert_eq!(m0.2, 1);
    assert_eq!(m0.0, m0.1);
    // 撤销删掉这一行，重做再建回来：一次新的写入，版本接着走、created_at 是原来的。
    l.run(Command::Undo);
    tick();
    l.run(Command::Redo);
    let m1 = l.meta("skipped_occurrences", &s);
    assert_eq!(m1.0, m0.0, "redo keeps created_at");
    assert!(m1.2 > m0.2, "redo bumps the version");
}

#[test]
fn undo_and_redo_bump_versions_and_keep_created_at() {
    let l = lib();
    let t = todo(&l, "任务");
    let m0 = l.meta("items", &t);
    tick();
    l.run(Command::Edit {
        id: t.clone(),
        title: Some("改过".into()),
        notes: None,
    });
    let m1 = l.meta("items", &t);
    tick();
    l.run(Command::Undo);
    let m2 = l.meta("items", &t);
    assert_bumped(m1, m2, "undo");
    assert_eq!(m2.0, m0.0);
    tick();
    l.run(Command::Redo);
    assert_bumped(m2, l.meta("items", &t), "redo");
}

#[test]
fn import_sets_created_at_and_version_on_every_row() {
    let l = lib();
    let ids = l
        .core
        .import(ImportBatch {
            projects: vec![ImportProject {
                title: "导入的项目".into(),
                notes: String::new(),
            }],
            todos: vec![ImportTodo {
                title: "导入的任务".into(),
                notes: String::new(),
                checklist: vec!["一".into()],
                project: Some(0),
            }],
        })
        .unwrap();
    for id in &ids {
        let m = l.meta("items", id);
        assert_eq!((m.0, m.2), (m.1, 1), "{id}");
    }
    let c = l.id_where("checklist_items", "title = '一'");
    let m = l.meta("checklist_items", &c);
    assert_eq!((m.0, m.2), (m.1, 1));
}

#[test]
fn no_synced_row_is_written_without_metadata() {
    // 一轮常用命令之后，每张同步表的每一行都有 created_at ≤ updated_at、version ≥ 1。
    let l = lib();
    let p = project(&l, "项目");
    let t = todo(&l, "任务");
    l.run(Command::CreateHeading {
        project: p.clone(),
        title: "阶段".into(),
    });
    l.run(Command::DuplicateProject { id: p.clone() });
    l.run(Command::SetRepeat {
        id: t.clone(),
        spec: daily(),
    });
    let raw = l.raw();
    for table in SYNCED_TABLES {
        let bad: i64 = raw
            .query_row(
                &format!(
                    "SELECT count(*) FROM {table}
                     WHERE created_at > updated_at OR version < 1 OR created_at < 1700000000000"
                ),
                [],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(bad, 0, "{table}");
    }
}
