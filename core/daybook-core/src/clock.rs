/// 本地日期与时刻的来源。生产环境读系统时间，测试注入固定值。
/// 核心会被界面层的后台线程持有，所以时钟必须能跨线程移动。
pub trait Clock: Send {
    /// 当前本地日期，`YYYY-MM-DD`。
    fn today(&self) -> String;

    /// 当前本地时刻，`HH:MM`；不知道时为 None。When 输入框据此判断只有时间的输入今天还来不来得及（K2）。
    fn now(&self) -> Option<String> {
        None
    }
}

/// 固定时钟：测试与共享样例使用，保证在任何机器上结果一致。
#[derive(Debug, Clone)]
pub struct FixedClock {
    day: String,
    time: String,
}

impl FixedClock {
    /// `time` 为本地时刻 `HH:MM`。
    pub fn at(day: &str, time: &str) -> Self {
        Self {
            day: day.to_owned(),
            time: time.to_owned(),
        }
    }
}

impl Clock for FixedClock {
    fn today(&self) -> String {
        self.day.clone()
    }

    fn now(&self) -> Option<String> {
        Some(self.time.clone())
    }
}

/// 可推进的时钟：测试跨零点、唤醒、时区变化和日期回拨。克隆共享同一个日期，
/// 测试留一份句柄，把另一份交给核心。
#[derive(Debug, Clone)]
pub struct ManualClock {
    day: std::sync::Arc<std::sync::Mutex<String>>,
    time: Option<String>,
}

impl ManualClock {
    pub fn new(day: &str) -> Self {
        Self {
            day: std::sync::Arc::new(std::sync::Mutex::new(day.to_owned())),
            time: None,
        }
    }

    /// 同 `new`，带一个固定的本地时刻 `HH:MM`（契约样例的 `clock.time`）。
    pub fn at(day: &str, time: &str) -> Self {
        Self {
            time: Some(time.to_owned()),
            ..Self::new(day)
        }
    }

    /// 改成另一个本地日：系统时间走过零点、睡眠后唤醒、换了时区或用户把日期往回调。
    pub fn set(&self, day: &str) {
        *self.day.lock().expect("clock lock") = day.to_owned();
    }
}

impl Clock for ManualClock {
    fn today(&self) -> String {
        self.day.lock().expect("clock lock").clone()
    }

    fn now(&self) -> Option<String> {
        self.time.clone()
    }
}
