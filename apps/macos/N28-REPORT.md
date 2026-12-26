# N28 报告：快速添加的提醒、清单拖动、上边拖动（没有重复）

分支 `w-n28`，从 main `fe9a6fc` 开出。提交范围 `fe9a6fc..` 本报告的提交，没有推送，也没有合进 main。

**结论**
- **重复：不做。** Things 3.1.1 在 Quick Entry 里禁用了它。协调者定了照 Things：⇧⌘R 在快速添加里什么都不做，也不会落到主窗口选中的任务上。
- **提醒**：⇧⌘A 打开 When，直接停在「添加提醒」。
- **清单**：按住右边的 ☰ 拖动排序，和卡片用同一份代码。
- **拖动面板**：按住标题上面那一条拖。底栏不拖。
- 核心、FFI、文案都没有改。

| 提交 | 内容 |
|---|---|
| `602c129` | ⇧⌘A、清单拖动、上边拖动、⇧⌘R 不起作用，以及测试 |
| `52489db` | 上边那一条改成自己跟踪鼠标，不用系统的 `performDrag`（原因见下） |
| `e4390b3` | 截图、截图探针；`docs/things-reference/README.md` 的 Quick Entry 一节、`docs/ui-design.md` §5.5 |
| 本报告 | `apps/macos/N28-REPORT.md` |

## Things 怎么做（2026-12-26 用 curl 取）

来源：Mac 发布说明，支持文章 2249437、2785159、2803585。

| 项 | 原话 | 结论 |
|---|---|---|
| 重复 | 3.1.1（2017-07-26）「Disabled the Items → Make Repeating command in Quick Entry pane.」 | Quick Entry 里没有。后面的发布说明里没找到恢复它的 |
| 重复（反面） | 2249437「All the shortcuts you are already familiar with from the main app also work in the Quick Entry window」 | 只是笼统的一句，没点名重复。以 3.1.1 为准 |
| 提醒 | 2803585「A reminder is set via When」，再点「+ Add Reminder」，输入时间，Done | 提醒是 When 的一步。2785159 的快捷键表里没有提醒 |
| 上边拖动 | 3.23.4「Increased the draggable area along the top edge of the Quick Entry window」；3.26「Fixed a bug where you couldn’t drag the Quick Entry window by its top edge」 | 上边能拖。没找到底栏能拖的说法 |
| 清单拖动 | 3.25「Improved drag and drop for checklist items inside a to-do」（写在触屏 Mac 的条目下） | 没找到专门说 Quick Entry 的 |

⇧⌘A 是 Errand 主窗口自己的键（K2），Things 没有对应的。2249437 说主窗口的快捷键在 Quick Entry 里都能用，所以让它在这里也能用。⌘S 照旧打开 When。

README 里 N19 写的「3.23.x」那几条，这次改成了准确的版本号。

## 做了什么

- **提醒**：⇧⌘A 打开的是同一个 When 选择器，挂在日历图标或日期行上。输入「3pm」回车，时间进日期行，焦点回到标题。
- **清单拖动**：把卡片里的拖动代码抽成 `ChecklistDrag`（`ChecklistViews.swift`），卡片和快速添加共用，卡片里原来那份删掉了。
  - 拖到外面松手，或按 Esc，都放回原位。Esc 不会关掉快速添加。
  - 刚松手、还在落下时就保存，存的是新顺序。
  - Errand 不在前台时，鼠标移上去也会出现 ☰。
  - 卡片有一处小变化：前一项还在落下时就拖另一项，前一次的移动现在会保留。
- **上边拖动**：标题上面整条宽度都能拖，标题照常接点击，打字的焦点不动。面板上边不会进菜单栏。
- **⇧⌘R**：快速添加开着时，菜单里的「重复…」置灰；键也不会传给主窗口。
- **保存**：还是一条核心命令，一次撤销全部收回。

**为什么不用 `performDrag`**：试跑时用它拖，面板会跟着指针走，但松手后滑到屏幕右边的固定位置，和往哪边拖无关。只有一个空面板的对照程序也这样，所以不是 Errand 的问题。当时屏幕上有一个系统授权框，是不是它引起的没有查清。

## 测试

先写测试，看着失败，再实现。新增 10 个：

- `AppKeyRoutingTests`：⇧⌘R 在快速添加里什么都不做，主窗口的选中项不变；关掉以后主窗口里照常能用。
- `QuickEntryFieldsTests`：⇧⌘A 停在提醒那一步；**每个字段都设一遍**（标题、备注、目标、When、提醒、截止日、标签、拖过的清单），一次保存、一次撤销。
- `QuickEntryLayoutTests`：拖动排序、Esc 放回、落下时保存、上边那一条的范围、面板跟着指针走、按下到松开的跟踪。
- `ChecklistDragTests`：前一项还在落下时拖另一项。

revert-check（每次改坏一处，跑相关的测试类，再恢复）：

| 改坏 | 失败的测试 |
|---|---|
| ⇧⌘A 不接 | 3 个 |
| ⇧⌘A 打开普通的 When | 2 个 |
| 「重复…」菜单不置灰 | 1 个（⇧⌘R 那个） |
| 路由器接所有窗口的键 | 1 个（只有 Esc 那个；菜单置灰还挡着 ⇧⌘R） |
| 上面两处一起改坏 | 2 个（含 ⇧⌘R 那个） |
| 快速添加的清单行没有 ☰ | 4 个 |
| 松手不换顺序 | 3 个 |
| 保存前不先落下 | 1 个 |
| 只在 Errand 在前台时出现 ☰ | 1 个 |
| Esc 不取消拖动 | 1 个 |
| 前一项的移动丢掉 | 1 个 |
| 拖到外面也算数 | 1 个 |
| 上边那一条盖住标题 | 1 个 |
| 上边那一条不移动面板 | 2 个 |
| 不管从哪里抓住的 | 2 个 |
| 面板能进菜单栏 | 1 个 |
| 按下后不跟踪 | 1 个 |

## 跑了什么

- `cargo test --workspace --no-fail-fast`：548 个通过，0 失败，4 个 ignored。clippy `-D warnings`、`fmt --check` 干净。
- `scripts/swift-test.sh` 在最后的代码上跑了两次，两次一样：1140 个测试，通过 1094，跳过 46，0 失败。跳过的都是截图探针，**没有跳过显示测试**。
- `scripts/csharp-binding-smoke.sh`：47 个通过。`scripts/app-smoke.sh`：ok。`scripts/unused-l10n-keys.py --check`：干净。

**在构建好的应用里试过**（后台启动，单独的数据目录，临时热键）：
- ⇧⌘A、「3pm」、回车：存成 12 月 27 日 15:00，焦点回到标题。
- ⇧⌘R：什么都没打开。
- 鼠标拖清单：顺序变了，存下来的也是新顺序。
- 按住上边拖：面板正好移动 (60, 40)，接着打字还在原来那一项。
- 前台应用和主窗口的位置一直没变。

试跑只设过一个提醒，撤销时已取消，最后两次启动的日志都是 0 个提醒。试跑前后 `app.errand.dev` 的偏好完全一样。

## 截图

`docs/things-reference/errand-quickentry2-{reminder,checklistdrag}-{light,dark}.png`。生成方法：`ERRAND_QUICKENTRY2_SHOTS=<目录> swift test --filter QuickEntry2ShotProbe`。

提醒那两张是把选择器拼到图标下面画的，没有阴影，深色那张四角的白色是拼图的底色。

## 要说明的

- **从快速添加设提醒时，不会请求通知权限。** 现在只有主窗口设 When 和「设置」会请求。从没授权过的人只用快速添加设提醒，不会看到授权框。这是原来就有的，这次没改，建议单独开一个任务。
- 试跑时我用了 `screencapture`，同一时间屏幕上有一个系统授权框：「orca-terminal-host」想绕过窗口选择器访问屏幕和音频。我没有点它，最后一次看时还在，请用户自己决定。
