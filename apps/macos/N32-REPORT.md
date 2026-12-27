# N32（macOS 端）：核心读取变快，界面不变

只改了核心，说明、前后计时、等价测试见 `core/N32-REPORT.md`。1 万条的库上（热）：随时 18.7 → 7.2 ms，标签页 17.4 → 1.7 ms，
DayClock 启动 23.8 → 0.05 ms。Swift 正式代码、FFI、契约样例没有因为 N32 改动；这里只多了一个截图探针 `ReadPathShotProbe`。

## 测试（合入 main `00426d2` 之后）

```
$ scripts/swift-test.sh   第 1 次、第 2 次   8 个测试包合计 1235 tests, 65 skipped, 0 failures
$ scripts/csharp-binding-smoke.sh            Total tests: 50, Passed: 50
$ scripts/app-smoke.sh                       app smoke: ok
```

65 个跳过 = 53 个截图探针（平时就跳过）+ 12 个要亮屏、未锁屏才跑的显示测试。**这 12 个在合并后的树上没有跑到**，两次都是锁屏：
- `CardLayoutTests` 5 个：testACardWithTagsIsAsTallAsItsRowAndShowsThePills、testAnExpandedCardIsExactlyAsTallAsItsRow、
  testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows、testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow、
  testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow
- `ChecklistInteractionTests` 3 个：testDraggingTheHandleReordersTheChecklistAndNeverStartsARowDrag、
  testEscapeDuringARealDragPutsTheItemBackWithoutACommand、testTheTableRefusesARowDragThatStartsInsideTheChecklist
- `GetInfoTests.testTheKeysReachTheDialog`、`NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、
  `PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`、`QuickEntryLayoutTests.testPressingTheStripTracksUntilTheMouseIsReleased`

合并前、还没加页缓存和筛选条连接顺序那两处时，屏幕是亮的，这些显示测试跑了：连续两次 0 failures，跳过的 50 个全是探针。

## 截图

`docs/things-reference/errand-n32-anytime-light.png` / `-dark.png`（随时，分组和筛选条）、
`errand-n32-tagpage-light.png` / `-dark.png`（标签页「出行」：项目自己带的、任务自己带的，和从项目继承、行上不显示标签的）。
在 AppLookHost 里离屏画，外观和 Errand.app 一样，窗口在最后面。重新生成：
`ERRAND_READPATH_SHOTS=<目录> swift test --filter ReadPathShotProbe`。

标签页截图里侧边栏还选着「随时」：探针先开随时再开标签页，标签不在侧边栏里。N32 没有改 Swift 正式代码，这不是这次引入的。

## Things 3 的对照

不改界面。标签继承、筛选的口径查了 Using Tags（article 2803581），见 `core/N32-REPORT.md` §4。
