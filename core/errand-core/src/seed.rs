//! 可复现的基准种子：固定随机种子生成中英文混排的任务、项目、备注和清单（design.md §7 第 5 条）。
//! 随机数用内置 SplitMix64，不依赖 `rand` 的版本行为，同一 `seed` 在任何机器上生成同一批数据。

use crate::{ImportBatch, ImportProject, ImportTodo};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SeedSpec {
    pub seed: u64,
    pub todos: usize,
    pub projects: usize,
}

impl SeedSpec {
    /// 基线规模：1 万任务、50 项目。
    pub fn benchmark() -> Self {
        Self {
            seed: 20261218,
            todos: 10_000,
            projects: 50,
        }
    }
}

/// 中文词：短词基准从这里取 1–2 字的片段。
pub const ZH_WORDS: &[&str] = &[
    "会议", "周报", "预算", "审批", "合同", "客户", "需求", "测试", "发布", "上线", "设计", "评审",
    "采购", "报销", "面试", "招聘", "培训", "复盘", "排期", "迭代", "文档", "接口", "数据", "报表",
    "茶叶", "牛奶", "快递", "体检", "机票", "酒店", "签证", "房租", "水电", "保险", "银行", "健身",
    "跑步", "读书", "电影", "旅行", "家务", "孩子", "学校", "作业", "医院", "药品", "生日", "礼物",
    "邮件", "电话", "整理", "备份", "更新", "检查", "确认", "联系", "提交", "准备", "安排", "跟进",
];

pub const EN_WORDS: &[&str] = &[
    "review",
    "deploy",
    "budget",
    "invoice",
    "meeting",
    "client",
    "design",
    "release",
    "backup",
    "report",
    "draft",
    "email",
    "call",
    "schedule",
    "renew",
    "pay",
    "book",
    "fix",
    "update",
    "write",
    "plan",
    "check",
    "sync",
    "QA",
    "API",
    "iOS",
    "macOS",
    "Windows",
    "Rust",
    "Swift",
    "server",
    "database",
    "onboarding",
    "roadmap",
    "quarterly",
    "dentist",
    "groceries",
    "passport",
    "flight",
    "hotel",
    "Café",
    "résumé",
    "naïve",
    "Zürich",
    "Straße",
    "100%",
    "v2.1",
    "#123",
];

const ZH_FILLER: &[&str] = &[
    "需要在本周内完成，记得提前和相关同事确认时间。",
    "上次讨论的结论是先做最小可用版本，再根据反馈调整。",
    "注意预算上限，超出部分需要单独审批。",
    "附件放在共享盘的项目目录里，命名按日期。",
    "如果对方没有回复，周五下午再跟进一次。",
    "这件事不急，但不要忘记。",
];

const EN_FILLER: &[&str] = &[
    "Follow up with the team before the end of the week.",
    "Keep the scope small and ship the first version early.",
    "Attach the latest numbers from the shared spreadsheet.",
    "If nobody replies, ping again on Friday afternoon.",
    "Not urgent, but should not slip past next sprint.",
    "Double-check the edge cases mentioned in the last review.",
];

/// SplitMix64：状态 64 位，输出质量足够生成测试数据。
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    fn below(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }

    fn chance(&mut self, percent: usize) -> bool {
        self.below(100) < percent
    }

    fn pick<'a>(&mut self, items: &[&'a str]) -> &'a str {
        items[self.below(items.len())]
    }
}

pub fn generate(spec: &SeedSpec) -> ImportBatch {
    let mut rng = Rng(spec.seed);
    let projects = (0..spec.projects)
        .map(|n| ImportProject {
            title: project_title(&mut rng, n),
            notes: if rng.chance(50) {
                filler(&mut rng, 2)
            } else {
                String::new()
            },
        })
        .collect();
    let todos = (0..spec.todos)
        .map(|_| {
            let title = todo_title(&mut rng);
            let notes = match rng.below(100) {
                0..=49 => String::new(),
                50..=89 => {
                    let n = 1 + rng.below(3);
                    filler(&mut rng, n)
                }
                // 长备注：约 10% 达到数百字
                _ => {
                    let n = 10 + rng.below(10);
                    filler(&mut rng, n)
                }
            };
            let checklist = if rng.chance(20) {
                let lines = 1 + rng.below(6);
                (0..lines)
                    .map(|_| {
                        let words = 2 + rng.below(3);
                        phrase(&mut rng, words)
                    })
                    .collect()
            } else {
                Vec::new()
            };
            let project = if spec.projects > 0 && rng.chance(75) {
                Some(rng.below(spec.projects))
            } else {
                None
            };
            ImportTodo {
                title,
                notes,
                checklist,
                project,
            }
        })
        .collect();
    ImportBatch { projects, todos }
}

fn project_title(rng: &mut Rng, n: usize) -> String {
    if n.is_multiple_of(2) {
        format!("{}{}项目 {}", rng.pick(ZH_WORDS), rng.pick(ZH_WORDS), n)
    } else {
        format!(
            "{} {} project {}",
            rng.pick(EN_WORDS),
            rng.pick(EN_WORDS),
            n
        )
    }
}

fn todo_title(rng: &mut Rng) -> String {
    match rng.below(100) {
        // 极短：一个中文词或英文词
        0..=9 => {
            if rng.chance(50) {
                rng.pick(ZH_WORDS).to_owned()
            } else {
                rng.pick(EN_WORDS).to_owned()
            }
        }
        // 纯中文
        10..=39 => {
            let n = 2 + rng.below(3);
            (0..n).map(|_| rng.pick(ZH_WORDS)).collect()
        }
        // 纯英文
        40..=64 => {
            let n = 2 + rng.below(4);
            (0..n)
                .map(|_| rng.pick(EN_WORDS))
                .collect::<Vec<_>>()
                .join(" ")
        }
        // 中英混排
        65..=89 => {
            let n = 3 + rng.below(3);
            phrase(rng, n)
        }
        // 长标题：≥40 字符
        _ => {
            let mut t = phrase(rng, 6);
            while t.chars().count() < 40 {
                t.push(' ');
                t.push_str(&phrase(rng, 3));
            }
            t
        }
    }
}

/// 中英混排短语：中文词直接相连，英文词前后加空格。
fn phrase(rng: &mut Rng, words: usize) -> String {
    let mut out = String::new();
    for i in 0..words {
        let zh = i % 2 == 0 || rng.chance(30);
        if zh {
            out.push_str(rng.pick(ZH_WORDS));
        } else {
            if !out.is_empty() {
                out.push(' ');
            }
            out.push_str(rng.pick(EN_WORDS));
            out.push(' ');
        }
    }
    out.trim().to_owned()
}

fn filler(rng: &mut Rng, sentences: usize) -> String {
    (0..sentences)
        .map(|_| {
            if rng.chance(55) {
                rng.pick(ZH_FILLER)
            } else {
                rng.pick(EN_FILLER)
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}
