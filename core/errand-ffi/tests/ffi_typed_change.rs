//! N59 Stage 4a：`FfiChange` 的 views/lists 类型化，外加核心算好的 derived（扇出结果）。
//!
//! 硬验收是**字符串投影逐字节不变**：类型化前 views 是 `View::as_str()`、lists 是
//! `area:/project:/heading:` 拼出来的字符串，契约样例和轨迹都按它比。这里把投影原样写一遍
//! （穷尽 match，漏变体编译报错），逐条对照核心的拼写。

use std::sync::{Arc, Mutex};

use errand_core::{ChangeSet, Command, CreateTarget, ListKey, NewTodo, View};
use errand_ffi::{
    ChangeListener, ErrandCore, FfiChange, FfiCommand, FfiCreateTarget, FfiDerivedView, FfiListKey,
    FfiListTarget, FfiView,
};

const TODAY: &str = "2026-12-18";

#[derive(Clone, Default)]
struct Recorder(Arc<Mutex<Vec<FfiChange>>>);

impl ChangeListener for Recorder {
    fn on_change(&self, change: FfiChange) {
        self.0.lock().unwrap().push(change);
    }
}

impl Recorder {
    fn last(&self) -> FfiChange {
        self.0.lock().unwrap().last().unwrap().clone()
    }
}

fn core() -> (Arc<ErrandCore>, Recorder) {
    let core = ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap();
    let recorder = Recorder::default();
    core.subscribe(Arc::new(recorder.clone()));
    (core, recorder)
}

/// 类型化前的拼写：`View::as_str()`。穷尽 match，绑定加变体这里就编译报错。
fn view_key(v: FfiView) -> &'static str {
    match v {
        FfiView::Inbox => "inbox",
        FfiView::Today => "today",
        FfiView::Upcoming => "upcoming",
        FfiView::Anytime => "anytime",
        FfiView::Someday => "someday",
        FfiView::Logbook => "logbook",
        FfiView::Trash => "trash",
    }
}

/// 类型化前的拼写：`list_key_str`。
fn list_key(k: &FfiListKey) -> String {
    match k {
        FfiListKey::Area { id } => format!("area:{id}"),
        FfiListKey::Project { id } => format!("project:{id}"),
        FfiListKey::Heading { id } => format!("heading:{id}"),
    }
}

fn derived_key(v: FfiDerivedView) -> &'static str {
    match v {
        FfiDerivedView::Repeating => "repeating",
        FfiDerivedView::Tomorrow => "tomorrow",
        FfiDerivedView::AllProjects => "all_projects",
    }
}

fn create(core: &ErrandCore, title: &str, target: FfiCreateTarget) -> String {
    core.execute(
        FfiCommand::Create {
            title: title.into(),
            notes: String::new(),
            target,
            after: None,
        },
        vec![],
    )
    .unwrap()
    .created_id
    .unwrap()
}

#[test]
fn every_view_variant_mirrors_the_core_view_and_keeps_its_spelling() {
    // 快照与恢复要文件库（内存库没有快照）。
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let core = ErrandCore::open(path.to_string_lossy().into_owned(), Some(TODAY.into())).unwrap();
    let recorder = Recorder::default();
    core.subscribe(Arc::new(recorder.clone()));
    create(&core, "A", FfiCreateTarget::Inbox);
    let report = core
        .notify_system_event(errand_ffi::FfiSystemEvent::Launch)
        .unwrap();
    let snap = report.snapshot.expect("daily snapshot");
    let change = core.restore(snap.path).unwrap();
    // 恢复通知全部系统视图：七个变体一次到齐，顺序与 View::ALL 相同。
    assert_eq!(
        change.views,
        vec![
            FfiView::Inbox,
            FfiView::Today,
            FfiView::Upcoming,
            FfiView::Anytime,
            FfiView::Someday,
            FfiView::Logbook,
            FfiView::Trash
        ]
    );
    assert_eq!(
        change
            .views
            .iter()
            .copied()
            .map(view_key)
            .collect::<Vec<_>>(),
        View::ALL.iter().map(View::as_str).collect::<Vec<_>>()
    );
    assert_eq!(recorder.last().views, change.views);
}

#[test]
fn list_keys_carry_the_container_id_as_payload_and_keep_their_spelling() {
    let (core, recorder) = core();
    let a = core
        .execute(
            FfiCommand::CreateArea {
                title: "生活".into(),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    assert_eq!(
        recorder.last().lists,
        vec![FfiListKey::Area { id: a.clone() }]
    );
    assert_eq!(list_key(&recorder.last().lists[0]), format!("area:{a}"));

    let p = core
        .execute(
            FfiCommand::CreateProject {
                title: "装修".into(),
                notes: String::new(),
                area: Some(a.clone()),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    assert!(recorder
        .last()
        .lists
        .contains(&FfiListKey::Project { id: p.clone() }));
    assert!(recorder
        .last()
        .lists
        .contains(&FfiListKey::Area { id: a.clone() }));

    let h = core
        .execute(
            FfiCommand::CreateHeading {
                project: p.clone(),
                title: "第一步".into(),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let t = create(&core, "买瓷砖", FfiCreateTarget::Inbox);
    core.execute(
        FfiCommand::Move {
            ids: vec![t],
            to: FfiListTarget::Heading { id: h.clone() },
        },
        vec![],
    )
    .unwrap();
    let lists = recorder.last().lists;
    assert!(lists.contains(&FfiListKey::Heading { id: h.clone() }));
    // 移进分组标题只通知它所在的项目和它自己，领域不动。
    assert_eq!(
        lists.iter().map(list_key).collect::<Vec<_>>(),
        vec![format!("project:{p}"), format!("heading:{h}")]
    );
}

#[test]
fn derived_carries_the_fanout_the_swift_binding_used_to_compute() {
    let (core, recorder) = core();
    let t = create(&core, "去看牙", FfiCreateTarget::Anytime);
    core.execute(
        FfiCommand::SetWhen {
            ids: vec![t],
            when: errand_ffi::FfiWhenInput::On {
                date: "2026-12-25".into(),
            },
        },
        vec![],
    )
    .unwrap();
    let change = recorder.last();
    assert!(change.views.contains(&FfiView::Upcoming));
    assert_eq!(
        change.derived,
        vec![FfiDerivedView::Repeating, FfiDerivedView::Tomorrow]
    );
    assert_eq!(
        change
            .derived
            .iter()
            .copied()
            .map(derived_key)
            .collect::<Vec<_>>(),
        vec!["repeating", "tomorrow"]
    );

    let p = core
        .execute(
            FfiCommand::CreateProject {
                title: "装修".into(),
                notes: String::new(),
                area: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let change = recorder.last();
    assert_eq!(change.lists, vec![FfiListKey::Project { id: p }]);
    assert_eq!(change.derived, vec![FfiDerivedView::AllProjects]);
    assert_eq!(derived_key(change.derived[0]), "all_projects");
}

#[test]
fn an_inbox_only_change_derives_nothing() {
    let (core, recorder) = core();
    let t = create(&core, "买猫粮", FfiCreateTarget::Inbox);
    core.execute(FfiCommand::Complete { ids: vec![t] }, vec![])
        .unwrap();
    let change = recorder.last();
    assert_eq!(change.views, vec![FfiView::Inbox]);
    assert!(change.lists.is_empty());
    assert!(change.derived.is_empty());
}

/// 同一条命令在核心与绑定上各跑一遍：views/lists/derived 的字符串投影逐条相同。
/// ID 是随机的，所以容器列表比的是「哪一种容器、第几个」，不是 ID 本身。
#[test]
fn the_typed_change_projects_back_to_the_core_change() {
    let (ffi, recorder) = core();
    let plain =
        errand_core::Core::open_in_memory(errand_core::FixedClock::at(TODAY, "09:00")).unwrap();
    let seen: Arc<Mutex<Vec<ChangeSet>>> = Default::default();
    let sink = seen.clone();
    plain.subscribe(Box::new(move |c| sink.lock().unwrap().push(c.clone())));

    let p_ffi = ffi
        .execute(
            FfiCommand::CreateProject {
                title: "装修".into(),
                notes: String::new(),
                area: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let p_core = plain
        .execute(Command::CreateProject {
            title: "装修".into(),
            notes: String::new(),
            area: None,
        })
        .unwrap()
        .created_id()
        .unwrap();
    let t_ffi = create(&ffi, "买瓷砖", FfiCreateTarget::Inbox);
    let t_core = plain
        .execute(Command::Create(NewTodo {
            title: "买瓷砖".into(),
            target: CreateTarget::Inbox,
            ..NewTodo::default()
        }))
        .unwrap()
        .created_id()
        .unwrap();
    ffi.execute(
        FfiCommand::Move {
            ids: vec![t_ffi],
            to: FfiListTarget::Project { id: p_ffi.clone() },
        },
        vec![],
    )
    .unwrap();
    plain
        .execute(Command::Move {
            ids: vec![t_core],
            to: errand_core::ListTarget::Project(p_core.clone()),
        })
        .unwrap();

    let got = recorder.0.lock().unwrap().clone();
    let want = seen.lock().unwrap().clone();
    assert_eq!(got.len(), want.len());
    for (g, w) in got.iter().zip(want.iter()) {
        assert_eq!(
            g.views.iter().copied().map(view_key).collect::<Vec<_>>(),
            w.views.iter().map(View::as_str).collect::<Vec<_>>()
        );
        assert_eq!(
            placeholder(&g.lists.iter().map(list_key).collect::<Vec<_>>(), &p_ffi),
            placeholder(&core_list_keys(&w.lists), &p_core)
        );
        assert_eq!(
            g.derived
                .iter()
                .copied()
                .map(derived_key)
                .collect::<Vec<_>>(),
            w.derived()
                .iter()
                .map(errand_core::DerivedView::as_str)
                .collect::<Vec<_>>()
        );
        assert_eq!(g.revision, w.revision);
    }
}

/// 核心容器列表的旧拼写（`list_key_str`）。
fn core_list_keys(lists: &[ListKey]) -> Vec<String> {
    lists
        .iter()
        .map(|l| match l {
            ListKey::Area(id) => format!("area:{id}"),
            ListKey::Project(id) => format!("project:{id}"),
            ListKey::Heading(id) => format!("heading:{id}"),
        })
        .collect()
}

/// 两边的项目 ID 不同名：换成同一个占位符再比，形状与拼写仍然逐字节比。
fn placeholder(keys: &[String], project: &str) -> Vec<String> {
    keys.iter()
        .map(|k| k.replace(&format!("project:{project}"), "project:<p>"))
        .collect()
}
