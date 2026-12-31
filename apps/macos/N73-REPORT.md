# N73 报告：设置 › 集成页重做

分支 `w-n73`，基 `main` 1048db3。没有 push、合并或安装。core 和 `Sources/ErrandList` 零改动（行高归 N74）。

**结果**：用户六条里归本任务的五条都做完了。串行醒屏双跑各 2158 条：2089 passed、69 skipped、0 failed；并行零红。

**合并前要知道的三件事**

1. 「打开接入文档」指向 GitHub `main` 上的 `docs/integrations.md`。**合并并推上去之前，这个链接是 404。**
2. 从面板移除（−）一个集成**不会关掉它**，这是 N68 起的行为，本任务没改，接入文档里写明了。要不要改成移除即关闭，由用户定。
3. 没有用装好的应用做 trial。界面证据来自 Errand.app 外观宿主（AppLookHost）里的测试和截图。

## 1. 用户的要求怎么落的

| 要求 | 做法 |
|---|---|
| ① 右侧不要 checkbox | 四个启用勾选框连同 handler 删掉，启用态只由左栏 switch 控制。原 handler 的重画在 descriptor 的 `setEnabled` 里都有，拨完照旧 `syncIntegrationRows()`。日历页「勾选哪些日历」是配置，保留 |
| ② 能添加外部集成＋文档 | ＋ 菜单末尾加分隔线和「外部集成…」，弹附在设置窗口上的 sheet；点「打开接入文档」才开浏览器。新建 `docs/integrations.md`，README 文档表加一行 |
| ③ 美化、对齐、滚动 | 见第 2 节 |
| ④ 教程按集成放 | 页级窄条拿掉。`IntegrationPlugin.guideSections` 决定按钮有没有：外部添加＝命令行／链接／安全说明，Jira、Teams 各新写一节，日历没有按钮。教程窗口复用同一个，换集成就换内容和标题，不抢前台 |
| ⑤ 关掉就不同步、不展示 | 见第 3 节 |
| ⑥ 行高 | N74 处理 |

## 2. 布局

- 左右两栏都用 `FlippedClipView`，内容顶对齐。
- 右详情宽度钉到 clip，高度是自然高度，两个方向的 `scrollElasticity` 都是 `.none`。内容不超出时可滚范围是 0，再关掉弹性就一点都滑不动；超出时滚到头为止。
- 左栏每行 32pt，switch 钉右边、用自己的尺寸，名字占剩下的宽度、太长就截断。选中底左右各缩 6pt。
- 表单的标签列同宽，字段左右边缘各成一条线。
- **左栏 220 → 240、窗口 700 → 720**：英文 “Calendar Events”＋徽章＋switch 在 220 里会截断。右详情仍是 479pt。
- 看截图后又修了四处：日历页的空行、左右底栏分隔线不齐、英文 Jira 页高出 5pt、占位文字被截断。都有用例钉住。

## 3. 关闭的语义

- **切走到收件箱**：它永远在，也和外部来源无关。应用层统一订阅，所有窗口一起处理；停在别处的窗口不动。
- **快速查找**：`isJumpAvailable` 由外面注入，ErrandQuickFind 不认识任何服务。面板开着时开关，列表当场变。
- **在途请求**：关闭时取消并作废，结果回来不改状态，也不挡重新打开后的取数。Teams 退出登录走同一条路。
- **429 退避**：原来等完还会再发一次，现在被取消就停（`HTTPClient.swift`，简报没点名，但属于「关了还在发请求」）。
- **日历**：关着时连日历列表也不读。没保存的勾选留着，重新打开还在。
- **重启**：核心不认 `jira`／`teams`／`calendar` 这几个视图键，恢复窗口时一律回到「今天」，不会停在已关掉的页面。

## 4. 文案

- 键 963 → 978，中英对齐，零未用键。删 4 个旧勾选框的键，新增 19 个。
- 仍在说「上面的开关」「允许外部添加」的文案，改成指向左栏或「外部添加」。
- Jira 教程写明要建**不带 scope** 的 token：带 scope 的只能走 `api.atlassian.com`，Errand 直接连站点。
- Teams 教程的重定向 URI 和权限有测试与 `OAuthConfig` 核对。

## 5. 测试

先红后绿：第一轮红灯 216 条、248 处失败，都是功能缺失。例外有三条：
`testNothingSyncsAfterTurningEverythingOff` 一开始就绿（钉的是已有行为）；
`testAnOpenQuickFindFollowsTheSwitch` 和 `testLoggingOutWhileFetchingStaysLoggedOut` 是后补的，靠变异 m04、m31 证明有效。

| 趟 | started | passed | skipped | failed |
|---|---|---|---|---|
| 串行 1（00:14 起） | 2158 | 2089 | 69 | 0 |
| 串行 2（00:20 起） | 2158 | 2089 | 69 | 0 |
| 并行 | 2143＋15 | — | — | 0 |

- 2158 ＝ 基线 2128 ＋ 新 33 − 旧 3（三条旧用例改名重写，因为它们断言的正是被删的勾选框和 220 宽）。
- 69 个跳过 ＝ 68 个截图探针（比基线多 N73 这一个）＋ 1 个 DisplayGuard，没有因为锁屏跳过的。
- 两趟各 19 次屏幕探针，全部 `dict_locked=0 asleep=0`。
- 日志：`/tmp/n73/serial-run{1,2}.log`、`probe-run{1,2}.log`、`parallel.log`。

### 之前两轮全量没过

1. **第一轮：进程崩溃，是本任务的缺陷，已修。** 服务的订阅强引用了应用，成了循环引用，应用放不掉。改成弱引用，加了 `testTheSubscriptionsDoNotKeepTheAppAlive`。同一轮并行还红了一条：新用例把界面语言留成了英文，已还原。
2. **第二轮：第二趟串行跨过午夜，红 5 条。** `ExternalPagesWiringTests` 和 `TeamsWiringTests` 在构造时就算好「今天」，断言时已是第二天。过后单跑全绿。这是既有写法，没改；**合并门别跨午夜跑**。
3. **同一轮并行红 1 条**：`ChecklistDragTests.testWithAnimationTheReorderRunsOnceWhenTheItemHasLanded` 等动画超过 2 秒。单跑 5 次都绿，相关代码没碰，判断是并行负载下的偶发。

## 6. 变异

32 处：**31 杀，1 等价**。每轮还原＋超时，收尾 `git status` 干净。

- **m29（拨日历开关后不重画）等价**：`CalendarService.setEnabled` 必走 `invalidate()`，它触发 `onStatus`，设置页已经重画过一次。保留是为了和另外几个集成写法一致。
- **m04（开关后快速查找不重算）**第一次存活，补用例后被杀。
- **m27（教程窗口抢 key）**第一次卡在 `ExternalPagesWiringTests` 超时，重跑被杀。那条用例不碰教程窗口；之后同一组测试连跑 14 次没有再卡。**卡住的原因没查明**，当时上面那个循环引用还在，但没有证据证明是它。

## 7. 截图

`/tmp/n73/shots/`，36 张，中英 × 浅深各 9 张，醒屏拍，不进仓库。文件名 `n73-<zh-Hans|en>-<light|dark>-<名>.png`：
`calendar`、`jira`、`teams`、`external_add`、`jira-short`（窗口变矮可滚）、`external-sheet`、`guide-jira`、`guide-teams`、`guide-external_add`。

`external-sheet` 的背景是透明的，因为截图方式拍不到系统的毛玻璃底。
重拍：`ERRAND_INTEGRATIONS_SHOTS=<目录> scripts/swift-test.sh --filter IntegrationsShotProbe`。

## 8. 没碰的东西

- 新增和改动的测试都用假服务、临时偏好和 `InMemorySecretStore`，不碰用户的数据、偏好和真钥匙串，不出网。
- 没有启动或安装 Errand.app。look 测试和截图只 `orderBack`，不激活应用。
- 两处例外：`testTheSettingsSwitchHidesThePage` 走应用真实的 `showSettings`，它本来就会 `makeKeyAndOrderFront`（既有接线测试也这样）；
  变异 m27 故意让教程窗口抢 key，跑的那一两次测试进程里的窗口确实成了 key。
- core 没改，所以没跑 cargo。
