# N32（macOS 端）：核心读取变快，界面不变

只改了核心，说明、前后计时、等价测试见 `core/N32-REPORT.md`。1 万条的库上（热）：随时 16.6 → 6.9 ms，标签页 16.4 → 1.7 ms，
DayClock 启动 22.4 → 0.05 ms。Swift 正式代码、FFI、契约样例没有因为 N32 改动；这里只多了一个截图探针 `ReadPathShotProbe`，修了一个测试（见下）。

## 测试（合入 main `c836f7f` 之后，`2f2255e`）

```
$ scripts/swift-test.sh   第 1 次、第 2 次   8 个测试包合计 1255 tests, 66 skipped, 0 failures
$ scripts/csharp-binding-smoke.sh            Total tests: 51, Passed: 51
$ scripts/app-smoke.sh                       app smoke: ok
```

66 个跳过 = 54 个截图探针（平时就跳过）+ 12 个要亮屏、未锁屏才跑的显示测试。**这 12 个在合并后的树上没有跑到**，两次都是锁屏：
- `CardLayoutTests` 5 个：testACardWithTagsIsAsTallAsItsRowAndShowsThePills、testAnExpandedCardIsExactlyAsTallAsItsRow、
  testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows、testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow、
  testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow
- `ChecklistInteractionTests` 3 个：testDraggingTheHandleReordersTheChecklistAndNeverStartsARowDrag、
  testEscapeDuringARealDragPutsTheItemBackWithoutACommand、testTheTableRefusesARowDragThatStartsInsideTheChecklist
- `GetInfoTests.testTheKeysReachTheDialog`、`NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、
  `PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`、`QuickEntryLayoutTests.testPressingTheStripTracksUntilTheMouseIsReleased`

合并前、还没加页缓存和筛选条连接顺序那两处时，屏幕是亮的，这些显示测试跑了：连续两次 0 failures，跳过的 50 个全是探针。

### 修了一个会偶尔失败的测试

在 `9d49a37` 上第 2 次跑时，`CardTagFieldTests.testTheTagIconTurnsIntoAnInlineFieldWithADropdownInsteadOfAPopover` 红了：下拉列表没在输入框下面。
- **不是 N32 或合并引入的**：锁屏时，把 main `c836f7f` 和 `w-n32` 交替单独跑这个测试，两边都是 25 次全红。
- **原因**：测试展开卡片后马上点标签图标，0.18 秒的行高动画还没走完。下拉列表按当时的位置摆好，输入框接着往下走，再量就对不上，所以每次差的数都不同。
- **修法**：点之前等行高走完（`RunLoopWait.rowsSettled`，别的测试已经在用）。只改测试，之后单独跑 25 次全过。
- **留给协调者**：正式代码只在显示下拉列表时算一次位置。照这个原因推断，用户在卡片展开的 0.18 秒内点标签图标，列表也会偏高，要等下一次按键才摆正。
  我没有在 App 里试过，也没有改。

## 截图

`docs/things-reference/errand-n32-anytime-light.png` / `-dark.png`（随时，分组和筛选条）、
`errand-n32-tagpage-light.png` / `-dark.png`（标签页「出行」：项目自己带的、任务自己带的，和从项目继承、行上不显示标签的）。
在 AppLookHost 里离屏画，外观和 Errand.app 一样，窗口在最后面。重新生成：
`ERRAND_READPATH_SHOTS=<目录> swift test --filter ReadPathShotProbe`。

标签页截图里侧边栏还选着「随时」：探针先开随时再开标签页，标签不在侧边栏里。N32 没有改 Swift 正式代码，这不是这次引入的。

## Things 3 的对照

不改界面。标签继承、筛选的口径查了 Using Tags（article 2803581），见 `core/N32-REPORT.md` §4。
