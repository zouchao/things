/// 本地日期与时刻的来源。生产环境读系统时间，测试注入固定值。
/// 核心会被界面层的后台线程持有，所以时钟必须能跨线程移动。
pub trait Clock: Send {
    /// 当前本地日期，`YYYY-MM-DD`。
    fn today(&self) -> String;
}

/// 固定时钟：测试与共享样例使用，保证在任何机器上结果一致。
#[derive(Debug, Clone)]
pub struct FixedClock {
    day: String,
}

impl FixedClock {
    /// `time` 为本地时刻 `HH:MM`；提醒排期接入后使用。
    pub fn at(day: &str, _time: &str) -> Self {
        Self {
            day: day.to_owned(),
        }
    }
}

impl Clock for FixedClock {
    fn today(&self) -> String {
        self.day.clone()
    }
}
