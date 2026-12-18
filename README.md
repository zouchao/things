# Daybook（暂定名）

一款复刻 [Things 3](https://culturedcode.com/things/) 交互模型的桌面任务管理应用，macOS 优先，同一套代码兼容 Windows。

> 名字还没定，"Daybook" 只是工作代号。正式发布前会改名（Mac App Store 上已有同名应用）。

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
