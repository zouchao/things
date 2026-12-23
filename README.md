# Errand

一款复刻 [Things 3](https://culturedcode.com/things/) 交互模型的桌面任务管理应用，macOS 优先，同一套代码兼容 Windows。

> **旧名字 Daybook。** 这个项目原来的工作代号是 Daybook，N1 起正式定名 Errand（中文界面也叫 Errand，不翻译）。
> 改名后：
> - 应用是 `Errand.app`，bundle ID `app.errand.dev`（原来是 `app.daybook.dev`）；
> - 数据在 `~/Library/Application Support/Errand/errand.sqlite`，可以用 `ERRAND_DATA_DIR` 改到别处（原来是 `DAYBOOK_DATA_DIR`）；
> - URL scheme 是 `errand://`，命令行工具叫 `errand`。
>
> 第一次启动新版本时，如果只有旧的 `Application Support/Daybook/`，应用会把它整个搬到 `Errand/`，库文件改成 `errand.*` 的名字，
> 再把 `app.daybook.dev` 的偏好（窗口位置、设置、快速添加快捷键……）复制一次。两个目录都在时用 `Errand/`，`Daybook/` 原样留着。
> 迁移不删除任何文件；设置了 `ERRAND_DATA_DIR` 时不迁移。已经预约的提醒属于旧应用，新应用会从资料库重新预约，系统会重新询问一次通知权限。
> 旧的 `daybook://` 链接（比如备注里存的）照样能打开，应用只生成 `errand://`。
> 默认标签「Errand / 跑腿」是 Things 自带的五个标签之一，和应用名无关。

## 与 Things 3 的关系

本项目**有意复刻** Cultured Code 出品的 Things 3 的产品设计：

- 任务模型：开始日期与截止日期分开、今天 / 今晚 / 计划 / 随时 / 某天 / 日志等视图；
- 组织方式：领域、项目、分组标题、清单；
- 交互：Jump Start、快速查找与 Type Travel、快速添加、拖拽改期；
- 键盘快捷键：尽量与 Things 3 Mac 版保持一致，方便 Things 用户迁移。

本项目与 Cultured Code **没有任何关联**，未获其授权或认可。"Things" 和 "Things 3" 是 Cultured Code GmbH & Co. KG 的商标，这里提到它们只是为了说明参考来源。

为尊重原作者的权利，本项目**不会**：

- 使用 "Things" 作为产品名、仓库名或应用图标上的文字；
- 使用 Things 的应用图标、插图、截图、音效或其他美术素材；
- 照搬 Things 的官网文案、帮助文档或应用内文字；
- 使用或反编译 Things 的任何代码。

所有图标、配色和文案都是本项目自己绘制和撰写的。如果你是 Things 的用户并且喜欢它，请继续购买和支持正版。

## 目前进度

只有设计文档和一个可交互的 HTML 原型，还没有开始写应用代码。

| 文件 | 内容 |
|---|---|
| [docs/requirements.md](docs/requirements.md) | 核心概念、范围、需求与验收标准、里程碑 |
| [docs/design.md](docs/design.md) | 技术方案：Rust 共享核心 + 原生界面（macOS：SwiftUI + AppKit；Windows：WinUI 3）+ SQLite，数据模型、重复规则、提醒、集成 |
| [docs/ui-design.md](docs/ui-design.md) | 视觉规范、组件、交互、快捷键对照表 |
| [docs/prototype.html](docs/prototype.html) | 可交互原型，用浏览器直接打开即可 |

## 原型怎么用

用浏览器打开 `docs/prototype.html`。右上角可以切换 macOS / Windows 外观和浅色 / 深色主题，按 `?` 查看全部快捷键。原型的数据只存在页面内存里，刷新后会恢复成示例数据。
