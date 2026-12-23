# Things 3 参照（只供对照，不打包进产品）

来源：Cultured Code 官方支持页 [Scheduling To-Dos](https://culturedcode.com/things/support/articles/2803579/) 的 Mac 演示视频与封面（2026-12-20 取）。

## 展开的任务卡片（when-picker-mac.jpg）

- 标题一行，复选框在左。
- 标题下面是备注，空的时候是灰色的「Notes」。
- 清单（用户截图）：蓝色描边的**圆形**复选框；清单文字与备注文字左对齐；每项下面一条很淡的分隔线；悬停时右端出现拖动把手 ☰。
- 底部一行：
  - 没有日期时，右下角是「📅 When」药丸（图标 + 灰字），旁边是标签、清单、截止日三个图标。
  - 选了日期后，日期变成左下角的「⭐ Today」，右下角只剩还没设置的图标。
  - 标签是彩色胶囊，显示在日期那一行上面（when-picker-flow.jpg 第 6 帧「Errand」）。
  - 有标签时右下角不再放标签图标，点胶囊那一行打开标签编辑；标签改了卡片马上跟着变（H1，对照 daybook-card-tags-*.png）。

## When 日期弹窗（Jump Start）

深色圆角弹窗，自上而下一列：

1. 输入框：打字用自然语言（tom、wed 8pm）。
2. ⭐ **Today**（当前选中的一行用强调色高亮）。
3. 🌙 **This Evening**。
4. 日历网格：星期一开头（Mon … Sun），**今天显示为 ★ 而不是数字**，今天之前的日子空着；只有一个 `>` 翻到下个月，没有年月标题栏。
5. 🗄 **Someday**。
6. ＋ **Add Reminder**（灰字）。

已有日期时最下面还有 **Clear**（官方文字：Clear 清除日期，任务回到 Anytime）。
键盘：↑↓ 在各行和日历之间移动，回车确认，Esc 关闭。

## 列表行（list-*.jpg，官方 [Today, Upcoming, Anytime, Someday](https://culturedcode.com/things/support/articles/4001304/) 配图）

- **标题紧挨复选框**（约 8pt），不为图标预留位置。
- 标题**前面**的小图标只在适用时出现，出现时插在复选框和标题之间：
  - ⭐ 今天：任务在今天，但当前列表不是「今天」（list-anytime「Borrow Emma's travel guide」）。
  - 🌙 今晚：同上，属于今晚（list-anytime「Pack bag for Olivia's field trip」）。
  - 🔄 重复：重复副本（list-upcoming「Practice Italian for 10 minutes」）。
  - 在「今天」列表里不显示 ⭐（今晚的在「今晚」分组里，也不显示 🌙）。
- 标题**后面**依次是：📄 备注图标、☰ 清单图标（小、灰），再后面是标签：灰色描边的胶囊（Errand、Phone）。
- 所属项目或领域：聚合列表（今天、收件箱、计划）里在标题**下面一行**灰字显示；按项目分组的列表（随时、某天）由分组标题代替，不重复显示。
- 截止日：最右边，红色旗 + 相对日期（today）。
- 「某天」里的任务复选框是**虚线**的；项目行是饼图进度圈 + 剩余数量的小框。
- 计划：按天分组（「19 Tomorrow」），组内照常是行。

## 展开的卡片里的日期（list-inbox.jpg）

- 有日期时，卡片底部单独一行「📅 Tue, Nov 11 🔔 19:00」；有截止日时再一行「⚑ Deadline: Fri, Nov 14  17 days left」。右下角只剩还没设置的图标（标签、清单）。
- 备注里的网址、邮箱自动识别成蓝色链接。

## Tags on Mac (support article 2803581, videos tags-creatingtags-mac / tags-removingtags-mac)

- `tags-create-mac-sheet.jpg`, `tags-create-mac-frames.jpg`: open a to-do, click the tag icon at the bottom right. The icon turns into an inline field ("Tags" placeholder) in place; a dark dropdown under it lists existing tags (Important, Errand, Home, …) and filters as you type. A name that does not exist shows a single blue row `New Tag "Phone"`; Return creates and applies it. Applied tags appear as green filled pills in a row above the date row, with the caret right after the last pill so you can type the next tag (same dropdown). Clicking outside closes; list rows show the tags as grey outlined pills.
- `tags-remove-mac-frames.jpg`: in the open card, click a pill to select it (turns blue), press Delete to remove that tag. In a list, select a row and press ⌃⌫ to remove all its tags.
- Tag several items / from a menu (same article, "Tag multiple to-dos at once → Tag Picker": "Select one or more to-dos, and press ⇧⌘T. Select a tag."; keyboard shortcuts article 2785159: "Toggle tag on/off within popover"): no Apply button, each pick toggles the tag at once. Errand (M1): row ⌃-click → Tags…, ⇧⌘T on a selection, several rows, project/heading ··· → Tags…, the sidebar area menu "Tags…" all open one dark arrowless panel (`AnchoredPanel` `.dark`, like Move): a "Tags" field that filters, the card's dropdown rows (`SuggestionListView`), blue `New Tag "X"`; a check on tags every selected item has, a dash on tags only some have; a click or Return writes at once (one undo per click) and the panel stays open; Esc / click elsewhere closes. `daybook-darkpanels-1-tags-rows-*.png`, `daybook-darkpanels-2-tags-new-*.png`.

## Sidebar icons (`sidebar-icons-colored.jpg`, `sidebar-project-mac.png`)
Inbox: blue tray. Today: yellow star. Upcoming: red/pink calendar. Anytime: teal stacked layers. Someday: tan/khaki archive box. Logbook: green book with a check. Trash: grey bin. Areas: green-outlined cube. Projects: grey pie.

## Move (article 9651894; `move-mac-basics-sheet.jpg`, `move-mac-advanced-sheet.jpg`, `move-mac-removing-sheet.jpg`, `move-mac-quickentry-sheet.jpg`, `move-and-dates-mac-detail.jpg`)
⇧⌘M or the → toolbar button opens a dark popover menu ("Move" placeholder search at the top) anchored to the selection/button: Inbox, ✕ No Project (current destination ticked), then each area (cube icon, colored) with its projects (pie icons) indented; long areas end with "Show N later projects". Typing filters; headings are hidden until typed; "far prep" matches project + heading words; a name with no match offers "+ New Project “…”" which creates the project and moves. After moving out of the current list a bar "1 to-do moved out of the Inbox [OK]" appears in place. Context menu (⌃-click a row): When…, Move…, Tags…, Deadline…, Complete ›, Shortcuts ›, Repeat…, Get Info…, Duplicate To-Do, Convert to Project…, Convert to Note, Delete To-Do, Remove From Project, Show in Project. Project ··· menu: Complete Project, When, Add Tags, Add Deadline, Move, Repeat…, Duplicate Project, Delete Project, Share…; its Move lists No Area + areas. Quick Entry: clicking the "Inbox" button opens the same Move menu.

## When / Deadline / natural language (articles 2803579, 9780167; `natural-language-mac-sheet.jpg`, `scheduling-mac-sheet.jpg`, `move-and-dates-mac-detail.jpg`)
In the open card the calendar icon turns, in place, into a "When" field with the Jump Start dropdown below; typing replaces the dropdown with dark suggestion rows: left the parsed result ("Tue, Mar 17, 2026" with the calendar icon, or "in 10 weeks"), right grey relative/absolute ("in 127 days", "Mon, Jan 19, 2026"); ↑↓ choose, Return applies. The flag icon does the same for Deadline (⇧⌘D) — "Deadline: Mar 10, 2026  120 days left" in the project header, "Deadline: Jan 19, 2026  70 days left" in the card. Works on closed (selected) to-dos too: ⌘S shows a compact dark field ("to|", "tom 10") under the selected row with the same suggestions. "wed jul" lists several Wednesdays as suggestions. The date row in the card shows ✕ to clear; Clear in the picker moves the to-do to Anytime. Examples: tod, 10-3, 10-3 9, 2p, 17d, 17d from jul9, jul9 + 17d, wed jul, 3rd wed jul, 3rd wed jul 2026, last fri jul, in 10 weeks (w, mo, y). Chinese also supported.

### Reminders (article 2803585 "Using Reminders", fetched 2026-12-22)
"A reminder is set via When." There is no separate reminder dialog: inside the to-do click the date → **+ Add Reminder** → type a time → Done; or type it in natural language ("tomorrow at 2pm", "tonight 8pm"). ⌘S works on a selected to-do. Deadlines have no reminder.
Errand (K2): ⇧⌘A / "Add Reminder…" opens Jump Start on its Add Reminder step (the card's date field when the card is open); a dated item keeps its day; the footer row reads "Reminder 15:00" once set; Clear removes date and reminder.
Time only ("3pm", "15:00", "下午3点", "15点", "9"): three suggestions — today if that time is still ahead, tomorrow, the day after; a bare 1–11 whose morning has passed gives this evening's hour for today. "15pm" is not valid 12-hour time; Things accepts it leniently, so Errand reads 13–23 + pm as that 24-hour time (15:00); "15am" stays invalid.

### Hover date icon (user's Today-list screenshot)
On hover a small grey calendar (the When symbol) appears left of a collapsed row's checkbox; clicking it opens Jump Start for that row. Errand: not while dragging, not on headings, forecasts, Logbook or Trash; VoiceOver gets a "When…" action on the row.

## Repeating (articles 2803564 "Using Repeating To-Dos", 3743733 "Choosing a Repeat Pattern"; `repeating-list-mac.jpg`)
- Create: File → New Repeating To-Do, or Items → Repeat on an existing to-do; projects via ··· → Repeat. Dialog: pattern "after completion" or daily/weekly/monthly/yearly; OK saves.
- Regular schedule extras: exact days with a + button (Mon–Fri, every 3rd Tuesday), an end date; "Add deadlines" checkbox with "N days earlier" (repeat on the 15th, 5 days earlier → appears on the 10th with deadline 15th). Reminder from the template.
- Template: blue circle-arrow in front of the title. Copies show "This is a copy of a repeating to-do" which jumps to the template. Clicking the rule on the template: Edit Rule…, Create Next Copy, Show Previous Copy, Pause / Resume, Stop (turns the template into a normal to-do). Batch pause/resume/stop on a multi-selection (not rule edit).
- Repeating list (Quick Find "repeat"): grouped by area/project like Anytime, loose ones first; ordered by next occurrence; paused/waiting at the bottom; each row: grey date chip ("Sep 2", "Thu") + blue circle-arrow + title.
- Rules: checklist items can't be ticked in a template; a copy can't be made repeating; a to-do inside a repeating project can't repeat on its own; completing the template or a scheduled copy in Upcoming completes early.
- Things 3.23 (Aug 21, 2026; blog "Repeating To-Dos, Refined", release notes) changed the look: "Repeating to-dos now show a regular checkbox, just like any other to-do"; "All generated copies of repeating to-dos now show a little grey repeat icon". `repeat-upcoming-before-323.png` (before: grey circle arrow in the checkbox slot, can't be checked — the same as the user's `upcoming-repeat-mac-user.png`) vs `repeat-upcoming-since-323.png` (now: checkbox + light-blue disc with a dark-blue arrow before the title, #CCDFFF / #1C60C2). No frames anywhere. `repeating-list-323.png`: the Repeating list in 3.23 (date chip + the same badge). `repeat-reschedule-323.png`: dragging a repeating to-do to another day (Make Exception / Update Rule for fixed schedules).
- Errand (N13): template and upcoming occurrence = checkbox + blue badge; copy = checkbox + small grey arrow; the Repeating list also lists upcoming copies; row menu "Repeat ›" submenu on templates and occurrences. `errand-repeatlook-*.png`.

## Official Things symbols (`symbols/*.svg`, from culturedcode.com/global/shared/2024-02-20/images/symbols-things3-*.svg)
- 32×32 single-path SVGs. Colours: inbox #1badf8, today #ffd400, upcoming #ff3370, anytime #39a89d, someday #ccbf7e, logbook #4cbf60, evening #80a4d6; area/project/deadline/repeat/when are #414750 (monochrome, tint them per appearance).
- Downloaded at the user's request for this personal clone; don't ship them anywhere public.

## Project notes (`project-notes-poster-mac.jpg`)
- A project shows its notes right under the title (regular body text, grey-ish), above the tag filter bar and the first heading. Click to edit in place; empty shows a "Notes" placeholder.

## Notes (articles 4438545 "Writing Notes in Things", 4651820 "Markdown Guide")
- Bullets: typing `- ` (also `*`, `+`, `•`, `1.`) starts a list; Return continues it; Space in front of the bullet or ⌘] indents, ⌘[ outdents.
- Markdown is styled live and the syntax stays visible (no hiding): `#`–`###` headings (⌃⌘1–6), `*italic*`/`_` (⌘I), `**bold**`/`__` (⌘B), `::highlight::` (⇧⌘U), `~~strike~~` (⌥⌘U), `> quote` (⌘'), `- list` (⇧⌘L), `1. list` (⌥⌘L), `- [ ] task` / `- [x]` done (⌘K) / `- [~]` canceled (⌥⌘K), task list (⌃⌘L), `` `code` `` (⇧⌘J), ``` fences (⌥⇧⌘J, smart punctuation off inside), `[Link](url)` (⇧⌘K, bare links auto-detected), `---`/`***` rule.
- Edit → Markdown menu and the same submenu in the notes context menu. Spelling and Grammar / Substitutions in the context menu.
- Find in Text (Edit → Find in Text, ⌥ turns it into Find and Replace) scoped to the open note.
- Titles never show styling. No images, no text colour, links shown at full length.

## All Projects (article 8491676 "Why Some To-Dos Get Stuck"; `all-projects-mac.jpg`, `project-steps-mac.jpg`)
- Quick Find "All Projects" opens the list. Title icon: two overlapping blue circles (projects stack). One section per area: green-outlined cube + bold area name, thin rule under it; loose projects (no area) first without a header.
- Project row: blue progress pie (real progress, completed / total to-dos), bold title, a small outlined box with the number of open to-dos, a grey page icon when the project has notes.
- Each area ends with grey "Show N later projects" (Upcoming/Someday projects), the list ends with "Show logged projects". "Logged Projects" in Quick Find lists completed ones.
- Colours: in the sidebar area cubes and project pies are grey; in the content area (list titles, All Projects, group headers) areas are green and project pies blue.

## Areas (article 6037627 "Split Up Areas to Sharpen Your Focus"; `areas-sidebar-ios.jpg`, `today-grouped-ios.jpg`)
- Areas are ongoing and can't be completed. File → New Area (iPhone: + → New Area; iPad: New List → New Area). Move existing projects into areas.
- A tag on an area is inherited by every to-do in it, including to-dos inside its projects: filter Upcoming / Today / search by that tag to see only that area.
- Things → Settings → General → "Group to-dos in the Today list" (iOS: Today → "Group by list"): Today shows a header per area/project (green cube or blue pie + bold name + ›, a rule under it) instead of the grey subtitle under each row.
- iOS sidebar: areas collapse with a chevron (⌄ expanded / › collapsed).

## Slim Mode (article 3238254 "Show and Hide Things' Sidebar", video `mac-sidebar.mp4`; `slim-mode-mac.jpg`, `slim-mode-titlebar-mac.png`; shortcuts article 2785159)
- ⌘/ (or dragging the sidebar edge, or a two-finger swipe) hides the sidebar. The big list title ("★ Today") stays exactly where it was; nothing is added under it.
- Instead, the window's titlebar shows the list name centred in small grey text with an up/down chevron ("Today ⌃⌄"). It is only there while the sidebar is hidden; showing the sidebar removes it.
- Navigation in Slim Mode: start typing (Quick Find) or press ⇧⌘O "Show navigation popover". The article doesn't show the popover itself; Errand drops it straight down from the titlebar name, left edge aligned, dark and arrowless like the Move menu (`move-mac-basics-sheet.jpg`: Things' menus never have an arrow).
- Errand (K1): `daybook-slim-1-title-*.png`, `daybook-slim-2-navigation-*.png`.

## Code fences in notes (article 4651820 "Markdown Guide"; `md-codefences-mac.jpg`)
- A ``` fenced block is one light-grey rounded rectangle (radius about 4pt) covering every line including both fence lines, as wide as the note's text area; the code sits slightly inset inside it in a monospaced font. Inline `code` only gets a background behind its glyphs.
- Errand (K1): same screenshots as Slim Mode (project notes and an open card).

## Dark vs. light panels (M1)
- Things' menus and pickers (When / Deadline, Move, Tags dropdown) are dark in both appearances. The user chose dark for dialog-type panels too, so Errand's Repeat dialog is dark in both appearances (`daybook-darkpanels-3-repeat-*.png`); the support articles show no picture of the Repeat dialog itself.
- Quick Find stays with the system appearance: article 2803584's Mac video poster (`quickfind-mac-poster.jpg`) shows a light, translucent popover (grey search field, blue highlight row, "Continue Search") in the light appearance. Search results and the Tags window follow it.

## Several windows (M2; shortcuts article 2785159 "Control windows", article 2803580 "Using Multiple Things Windows"; `project-completed-mac-dark.png`)
- The two small overlapping grey squares at the window's top right are the New Window button. A click opens a new window showing Today (same as ⌃⌘N); ⌥-click opens the list you're in.
- Open in a new window: ⌘Return or ⌘-click a Quick Find result; ⌘-click a project or area; on a selected project row ⌘Return or ⌘ double-click; ⌘-click project/area headings; ⌥ + row menu "Show in Project"; ⌘-click a Things URL in notes.
- With several windows open, Things suggests hiding the sidebar (Slim Mode). Dragging to-dos between windows is documented for iPad only. The articles say nothing about restoring extra windows on relaunch.
- Errand (M2): SF Symbol `square.on.square` in grey (not Things' artwork), `daybook-windows-*.png`.

## Renamed to Errand (N1)
- The app's own name is Errand (it was Daybook; screenshots made before N1 keep their `daybook-*` names). Things' app menu carries the app's name (shortcuts article 2785159: "Things → Settings → Quick Entry"), the standard macOS About / Hide / Quit items under it; Errand's reads "About Errand / Hide Errand / Quit Errand", and the zh-Hans menu also says Errand («关于 Errand», «退出 Errand»): the name is not translated.
- Things' default tag "Errand" is a tag, not the app name: it stays (zh-Hans 「跑腿」).
- `errand-main-light.png`, `errand-main-dark.png`: the main window after the rename (`ERRAND_MAIN_SHOTS=<dir> swift test --filter ErrandShotProbe`).

## Drag to-dos between windows (N3; article 2803582 "Using Gestures" → "Drag to-dos between windows (iPad only)", article 2803580 "Using Multiple Things Windows", article 4001304)
- 2803582: "On iPad, with multiple Things windows open, you can drag and drop to-dos between different lists and insert them exactly in the desired spot." The article lists it under iPad only; the Mac part of 2803580 still gives "drag & drop to-dos from one list to another" as a reason to open a second window. "Drag and drop multiple to-dos at once: select multiple to-dos … all of the other to-dos you've selected will be dragged and dropped as well." "In Upcoming, use drag and drop to quickly reschedule" (also 4001304: "Change a to-do's start date by simply dragging and dropping it on another day").
- The articles don't say what a drop does in each list. Errand: the same as the Move menu or the date command for that list, then placed at the drop point (Inbox, project, heading, area without project, Today, This Evening, the Upcoming day, Anytime, Someday). A grouped Today only changes the date (Things says nothing about it; Errand's own drag inside a grouped Today also never changes the list). Logbook, Trash, tag, Repeating and All Projects refuse it, with no insertion line. Project rows still only go onto sidebar areas.
- `errand-crosswindow-light.png`, `errand-crosswindow-dark.png`: two windows in Slim Mode, two inbox to-dos being dragged into the project 搬家, insertion line between 订车 and 退押金 (`ERRAND_CROSSWINDOW_SHOTS=<dir> swift test --filter CrossWindowShotProbe`). The insertion line and the drag image are drawn by the probe: NSTableView only draws them during a live drag.

## Restoring windows after a relaunch (N2; Mac release notes, `culturedcode.com/things/releasenotes/`, fetched 2026-12-23)
- The support articles (2803580 "Using Multiple Things Windows", 2785159 shortcuts) still say nothing about relaunch. The Mac release notes show Things does keep its window state across relaunches:
  - 3.10.1 (Nov 5, 2019): "Fixed an issue where the visible-or-not state of the sidebar would be lost when the app was restarted."
  - 3.13.2 (Nov 12, 2020): "Fixed an issue where slim windows could be restored to an incorrect size."
  - 3.15.21 (Sep 14, 2022): "Fixed a bug where a window's contents wouldn't be restored if the app was relaunched while the Preferences window was open."
  - 3.9 introduced multiple windows; 3.26 (Dec 22, 2026) lets its MCP server "Open and position Things' windows".
- So windows come back with their list ("contents"), size and sidebar (Slim Mode) state. The notes don't say whether this uses macOS window restoration or Things' own store, or how the "Close windows when quitting an app" setting is treated; no Things install here to test.
- Errand (N2): restores every main window from the library's `window_state` table, itself, regardless of that system setting. Nothing visible changes, so no new screenshots.

## Dragging checklist items (N5; article 2803582 "Using Gestures" → "Edit a checklist", video `gestures-editchecklist.mp4`; `checklist-drag-ios-poster.jpg`, `checklist-drag-ios-frames.jpg`)
- "Tap and hold on the grip (three horizontal lines) on the far right of a checklist item to drag it up or down." The video (iPhone; the Mac articles say nothing more) shows the item moving in place inside the open card while the other items slide to make room; nothing turns grey and nothing leaves the card.
- Errand (N5): the same in place, not a drag image. Press ☰ (closed hand): the row lifts (opaque card background, faint outline and shadow) and follows the pointer vertically, clamped to the checklist; the rows it passes slide one row up or down (0.2 s ease-in-out) to open a gap. Release: it slides into the gap, then one `checklist.reorder` (one undo step). Esc or a release outside the card: everything slides back, no command. Only layer transforms move, so the card height never changes. Reduce motion: the same moves without animation. `errand-checklistdrag-light.png`, `errand-checklistdrag-dark.png` (mid-drag, gap open; `ERRAND_CHECKLISTDRAG_SHOTS=<dir> swift test --filter ChecklistDragShotProbe`).

## Naming new lists and headings in place (N4; articles 2803577 "Using Headings in Projects", 6037627 "Split Up Areas", 2785159 shortcuts; fetched 2026-12-23)
- Shortcuts: New project ⌥⌘N, New heading ⇧⌘N, New heading with selection ⌥⇧⌘N. New Area: File → New Area / sidebar "+ New List" → New Area (no shortcut).
- New Heading: "Add a heading under existing to-dos by selecting the last one and then using the menu or keyboard shortcut." Headings only exist in projects. With Selection: "The to-dos you've selected will move under the new heading."
- `headings-create-ios-frames.jpg`, `headings-new-placeholder-ios.jpg` (frames of headings-ios-create.mp4): the new heading appears at once in the list as a row with grey placeholder "New Heading", caret at the start of the row, ··· on the right; typing replaces the placeholder ("T|" → "Things to buy"). No dialog. `headings-hero-mac.jpg`, `headings-project-mac.jpg`: Mac heading rows are blue semibold text over a thin rule with ··· at the right.
- The articles show no picture of naming a new project or area. Things itself keeps an untitled project; the user wants an empty name to cancel, so Errand doesn't follow Things there. Things isn't installed on this machine, so the sidebar behaviour couldn't be checked first-hand.
- Errand (N4): ⌥⌘N / New Area add a row to the sidebar where it will live (a project at the end of the selected area, or of the area the open project belongs to; loose projects at the end of the loose group; an area at the end). The row is selected, and the caret sits in the row's own label with the row font and indent, no bezel, placeholder 「新建项目」/「新建领域」. Return creates it (one undo step) and opens it; Return with an empty name, or Esc, removes the row, writes nothing and adds no undo entry. ⇧⌘N inserts a heading row right under the selected to-do (the to-dos after it in the same group move under it, as they would in Things) or at the end, caret in the row, placeholder 「新分组标题」, the heading row's own style. Double-clicking a sidebar project/area, double-clicking a heading, heading ··· → Rename and the sidebar area menu's Rename all edit in place. An empty name or Esc keeps the old one. `errand-inplace-1-project-*.png`, `errand-inplace-2-heading-*.png`.

## Reordering areas and projects in the sidebar (N6; article 2803582 "Gestures" → "Drag lists", video `gestures-dragginglists.mp4`; Mac release notes; shortcuts article 2785159; fetched 2026-12-23)
- 2803582: "Tap and hold on a list to grab it … When dragging an Area, every Project inside of it will move with it." `sidebar-reorder-ios-poster.jpg`, `sidebar-reorder-ios-frames.jpg` (iPhone): the project "Onboard Julia" is lifted (blue highlight) and moved up inside the area Work, past "Order Team T-Shirts", "Write User Guide" and "Prepare Presentation"; the other rows slide to make room.
- Mac release notes: 1.0 RC "It is now possible to reorder projects and areas in the sidebar"; 1.4 "Projects belonging to different Areas can now be arbitrarily reordered in the sidebar"; 3.9 "Drag and drop of projects and areas in the sidebar is now immediately reflected throughout the entire UI"; 3.15 fixed "the order of sections in Today (when Today is grouped) would not change after reordering lists in the sidebar"; 3.15.14 fixed "incorrect placement of the drop target when dragging projects not assigned to areas". No Mac picture of the drop indicator.
- Keyboard: 2785159 has ⌘↑ / ⌘↓ / ⌥⌘↑ / ⌥⌘↓ only for "Move item up/down/to top/to bottom" (to-dos in a list) and ⌃⌥⌘↑ / ⌃⌥⌘↓ only to *navigate* the sidebar. Nothing reorders sidebar items from the keyboard, so Errand adds no key.
- Errand (N6): drag an area row between two areas (before an area row, on the blank row between groups, or at the very end) → `area.reorder`, its projects come along. Drag a project row between two projects, right under an expanded area row, or into the loose group → `project.reorder` with that area (moving it there in the same command, one undo step). Dropping a project *on* an area row still moves it to the end of that area (K4). The standard NSTableView `.gap` feedback (like the to-do list) appears only where the drop is valid: never between system lists, Logbook or Trash, never for an area inside another area's projects or among loose projects, never under a collapsed area. To-dos dragged onto the sidebar still only drop *on* a list. Every window's sidebar updates at once. `errand-sidebarreorder-light.png`, `errand-sidebarreorder-dark.png`: 周报 dragged from 工作 into 家 between 装修 and 买车, gap and line drawn by the probe (`ERRAND_SIDEBARREORDER_SHOTS=<dir> swift test --filter SidebarReorderShotProbe`).

## Upcoming and Someday inside an area (N8; the user's Things screenshot of an area, not committed; articles 4001304, 2785159, Mac release notes, fetched 2026-12-23)
- The screenshot (area "Review", dark): the current project row (★ weekly, count 0); then a section header with the small red Upcoming calendar icon, bold "Upcoming" and a full-width rule under it, like the other section headers; under it the scheduled project row (grey date chip "18 Mar", weekly, count 5, bell); "Hide later items" is the last row, after the section.
- 4001304: "Inside of projects, inactive to-dos take a back seat beneath their active counterparts." 2785159: ⇧⌘E "Show/Hide later items — Inside of projects and areas". Release notes: 3.11.2 "Adjusted the spacing between Someday to-dos and projects inside areas" (Someday items are their own block in areas); 3.5.1 "Someday to-dos/projects would not be affected by tag filtering inside projects/areas" (fixed: the tag filter covers them); 3.26 "revealing a repeating to-do in an area when its Later Items section was collapsed"; 3.15 "moving a scheduled to-do to a different heading via keyboard" (inside projects scheduled to-dos stay under their headings). Nothing shows the Someday block's header; Errand gives it the same header with the Someday box icon.
- No article says what dropping a to-do into the Upcoming block does. Errand refuses it (no insertion line), and dragging a scheduled row out into the current part too: Upcoming is ordered by date, so a drop could only mean "set a date", which the When picker does.
- Errand (N8): area pages only. Current items, then `upcoming` (future start date, by date, then area order), then `someday`; empty blocks never show; ⇧⌘E / the toggle removes both blocks and the toggle stays last ("Show N later items" at the bottom when hidden, as before). Project pages are unchanged (later items at the end of each heading's rows, toggle in front of the first later item). `errand-areaupcoming-light.png`, `errand-areaupcoming-dark.png` (`ERRAND_AREAUPCOMING_SHOTS=<dir> swift test --filter AreaUpcomingShotProbe`).

## Continue Search (N9; article 2803584 "Searching and Navigating with Quick Find", video `mac-quickfind-continuesearch.mp4`; `mac-quickfind-continuesearch-poster.jpg`, `continuesearch-mac-checklist-hit.png`, `continuesearch-mac-open-hit.png`, `continuesearch-mac-logbook-hit.png`, fetched 2026-12-23)
- "Initially, Quick Find only looks at the names of to-dos, projects, areas, as well as tags." "To include your notes, checklists, and completed items from the Logbook in the search scope, hit Continue Search at the bottom of the Quick Find popover."
- In the video, "resume" matches no title, so the popover has only the field and the highlighted "Continue Search" row. Return or a click opens the main area as a **Search** page: big "🔍 Search" title, an editable rounded search field with ✕, the tag filter bar ("All", "Important"), then the hits.
- A hit found by its checklist shows the item's checklist line(s) under the title with the match highlighted yellow ("Update **resume** · Draft my introduction · Ask John…"). Double-clicking it opens the to-do's card in place on that page, with the checklist visible.
- Logged hits are grouped under a green "Logbook" header: blue ticked checkbox, blue completion date ("Sep 3", "04/30/2024"), title with the match highlighted, project under it.
- The article and video show no extra scope for heading contents or area notes (areas and headings have no notes in Things).
- Errand (N9): the results page is a panel like the other popups (L4), not a list in the main area. It has the "搜索 / Search" title, an editable field that searches again as you type, the tag bar, and ↑↓ / Return / Esc. A body hit shows the matching line, highlighted, under the title; a logged one shows "日志 · / Logbook ·" before it plus the completion-date chip. Opening a to-do hit reveals it in its list (or the Logbook) and opens its card. `errand-continuesearch-{1-quickfind,2-results,3-opened}-{light,dark}.png` (`ERRAND_CONTINUESEARCH_SHOTS=<dir> swift test --filter ContinueSearchShotProbe`).

## The "+ New List" menu (N14; the user's screenshot `newlist-menu-mac-user.png`, article 6037627, videos mac-sidebar.mp4 / gestures-addproject.mp4 / meettheallnewthings.mp4, fetched 2026-12-23)
- The sidebar footer "+ New List" opens a dark rounded popup right above the button, about as wide as the sidebar, two rows: project pie + bold "New Project" + lighter "Define a goal, then work towards it one to-do at a time."; area cube + bold "New Area" + "Group your projects and to-dos based on different responsibilities, such as Family or Work." (three lines). The hovered row is blue with white text and icon. No key equivalents in the popup.
- The user's window is in the light appearance and the popup is still dark, like Move / When / Tags. No light-appearance picture or Chinese wording could be found (articles and videos don't show this popup; the zh-Hans support pages 404).
- Errand (N14): `AnchoredPanel` `.dark` with the new `.above` placement (4pt above the button, below only if there is no room), left edge 8pt inside the sidebar, width sidebar − 16. Sidebar icons (grey quarter pie, cube), bold 13pt title, wrapped 12pt description. First row highlighted; hover / ↑↓ move it; Return or a click runs `project.create` / `area.create` (the in-place draft, N4); Esc or clicking elsewhere closes. VoiceOver: a menu with one menu item per row (title as label, description as help). zh-Hans 「确定一个目标，然后一项一项地完成它。」「按不同的职责（如家庭或工作）把项目和待办分组。」. `errand-newlistmenu-light.png`, `errand-newlistmenu-dark.png` (`ERRAND_NEWLISTMENU_SHOTS=<dir> swift test --filter NewListMenuShotProbe`).

## Trash only when it holds something (N16; `sidebar-project-mac.png`, `sidebar-deadlines-mac.png`, `areas-sidebar-ios.jpg`; support articles and Mac release notes fetched 2026-12-23)
- `sidebar-project-mac.png` (Things 3 Mac): the Logbook group is Logbook alone, nothing under it. `sidebar-deadlines-mac.png` (Things 3 Mac): Logbook then a grey Trash row. `areas-sidebar-ios.jpg`: Logbook alone. So Things shows the Trash row only some of the time; the articles never say so in words. Things isn't installed here, so the rule (empty → hidden) is read off the pictures and is what the user asked for.
- Mac release notes mention Trash only for dragging onto it ("Restored the ability to drag a to-do onto the Trash list in the sidebar", "drag projects in the sidebar into the Trash"), dragging out of it, its sort order and Empty Trash. Nothing about hiding.
- Errand (N16): the Trash row is hidden while the Trash view would be empty (no trashed to-dos or projects in any state; trashed projects carry their headings and children). It appears as soon as something is deleted, and goes after Empty Trash, after restoring the last item, and after undo/redo back to zero, in every window at once. A window that is showing the Trash when it becomes empty keeps the row, selected, until the user goes elsewhere; ⌘7 opens an empty Trash and shows its row for as long as it is open. A hidden row is no drop target; Delete (menu or the ⌫ key) still trashes. With no loose projects, the gap under Logbook takes a dragged project out of its area, as the gap under Trash does. `errand-trashhidden-1-empty-*.png`, `errand-trashhidden-2-something-*.png` (`ERRAND_TRASHHIDDEN_SHOTS=<dir> swift test --filter TrashHiddenShotProbe`).

## Convert to Project (N12; article 8491676 "Why Some To-Dos Get Stuck", article 2803577 "Using Headings in Projects", Mac release notes, fetched 2026-12-23; `converttoproject-mac-checklist.jpg`, `converttoproject-mac-project.jpg`, `converttoproject-mac-list.jpg`)
- 8491676: "Convert to-dos to projects. If a to-do with a checklist becomes unwieldy, just convert it to a project, instantly turning each checklist item into its own to-do." Mac: "Control-click on the to-do → Convert to Project…"; mobile: "Tap the to-do → ··· → Convert to Project." Its pictures: an open to-do "Renew passport" in the area Family with five checklist items, the first two ticked (`converttoproject-mac-checklist.jpg`); a project page (`converttoproject-mac-project.jpg`).
- 2803577 (headings): "In the menu bar at the top of your screen click Items → Convert to Project", "Control-click on a heading and select Convert to Project". So the command lives in the Items menu and the context menu. The context-menu order (article 9651894, above): … Duplicate To-Do, Convert to Project…, Convert to Note, Delete To-Do …
- Release notes: 3.17 "Disabled the “Convert to Project” command in a repeating to-do’s ••• menu"; 3.15.8 "context menu overlays weren’t removed when converting to-dos into projects"; 3.15.9 "Removed superfluous animations when converting a to-do or heading into a project"; 3.22.2 a crash "when attempting to convert to-dos or projects into repeaters" (that's Repeat, not this).
- Shortcuts article 2785159 has no key for it.
- Not documented anywhere: what happens to ticked checklist items, the to-do's dates/tags/area, a to-do inside a project or heading, Inbox, completed to-dos, multiple selection, what is shown afterwards. Things isn't installed here to try. Errand's choices are in `apps/macos/N12-REPORT.md`.
- Errand (N12): `todo.convert` (one undo step). The to-do becomes the project in place (same ID: title, notes, tags, When, reminder, deadline stay); a to-do in a project becomes a project in that project's area; an Inbox to-do becomes an Anytime project. Checklist items become its to-dos in order, ticked ones as completed to-dos. Row context menu (between 复制任务 and 删除任务) and the Items menu 「项目」; no key; one open, non-repeating to-do only. Afterwards the project opens and is selected in the sidebar. `errand-converttoproject-1-menu-*.png` (menu drawn by the probe), `errand-converttoproject-2-project-*.png` (`ERRAND_CONVERTTOPROJECT_SHOTS=<dir> swift test --filter ConvertToProjectShotProbe`). CLI: `errand todo convert <id>` (`errand://convert-todo?id=…`).

## Deadlines list (N17; articles 2803579 "Special Lists", 2803584 "Searching and Navigating with Quick Find", 9596775 "Things Shortcuts Actions", 2785159 shortcuts; Mac release notes; user's screenshot `deadlines-list-mac-user.png`; fetched 2026-12-23)
- 2803579: "Deadlines shows all items with a deadline, in chronological order. To access these lists, just type their name into Quick Find. You can also create a widget for them, or access them through a custom Shortcut." 2803584: "Deadlines – everything with a deadline", reachable from View → Go To (Mac, iPad windowed) or by typing in Quick Find; "these lists can't be pinned to the sidebar". 9596775 lists it under "Built-in lists that are hidden, but can be navigated to via Quick Find". 2785159: "Deadlines list ⌘F + 'Dead…'".
- Release notes: "New list: search for 'Deadlines' – all your upcoming (or passed!) deadlines, neatly sorted" (overdue items are in); "Fixed a bug that caused repeating items' templates to show in the Deadlines list" (templates are out, copies are in); "Fixed a bug that prevented repeating items' instances from showing in the Deadlines widget"; "Fixed a bug in the Deadlines list where the year of a to-do's deadline would be shown even in a section that already showed the year" (later sections are years).
- Screenshot: red flag + "Deadlines", tag bar (All, Podcast, Video, ···), plain bold headers "Today", "Tomorrow", "April", to-dos (checkbox, ⭐, checklist count, tag pills, the area or project in grey underneath) and projects (pie, open count), right side red flag + red "today" when due, grey flag + grey "1 day left" / "2 days left" otherwise.
- Nothing found says how the overdue group is titled, nor whether completed-but-not-logged, Someday items or to-dos in Someday projects are shown.
- Errand (N17): Quick Find "Deadlines / 有截止日期" (also "ddl") opens it; groups Overdue / 已过期, Today, Tomorrow, weekday names up to a week ahead, months (this year: month name; next year: "April 2027"), then years after 12 months. Members are the same as the app-wide tag view (no Logbook, no Trash, no templates or their subtrees, no forecasts); Someday items and to-dos inside Someday projects are in, since a deadline does not depend on When. Read-only, not in the sidebar. `errand-deadlines-{light,dark}.png` (`ERRAND_DEADLINES_SHOTS=<dir> swift test --filter DeadlinesShotProbe`).

## To-do context menu (N18; user screenshot `context-menu-mac-user.png`, release notes 3.11 / 3.24.1 / 3.26, article 2803573, fetched 2026-12-23)
- Order (to-do inside its own project, so no Show in Project): When… ⌘S · Move… ⇧⌘M · Tags… ⇧⌘T · Deadline… ⇧⌘D · Complete › · Shortcuts › · — · Repeat… ⇧⌘R · Get Info… · Duplicate To-Do ⌘D · Convert to Project (no ellipsis here) · Delete To-Do ⌫ · — · Remove From Project · — · Share ›. Shortcuts are shown on the right like a menu bar menu.
- Get Info (3.11): "See the exact date and time when a to-do or project was created or completed", a dialog. Share › has Copy Link (URL scheme article); 3.26 adds Copy As plain text / JSON / link. 3.24.1 adds Ask Siri.
- Errand (N18): the same order; keys come from `MacKeymap` like the menu bar. Shortcuts › = the "Edit dates" commands of article 2785159 (Start Today/Evening/Anytime/Someday, start ±1 day/week, deadline ±1 day/week, Clear Deadline). Titles follow the selection ("Duplicate 2 To-Dos", "Delete Project", "Delete 3 Items"). Project rows have no Convert / Remove From Project; Remove/Show in Area for area to-dos; Show in Project only when not in that project. Trash: Put Back — Get Info… — Share ›. Heading rows: the heading's ··· actions. Get Info… is disabled (timestamps don't reach the app yet). Share ›: Copy, Mail/Messages/AirDrop, More… (system picker); plain text title + notes, no link (no URL scheme). Not done: Convert to Note, Ask Siri. `errand-contextmenu-light.png`, `errand-contextmenu-dark.png`.

## Quick Entry fields (N19; the user's screenshot `quick-entry-mac-user.png`, `move-mac-quickentry-sheet.jpg`; articles 2249437 "Adding To-Dos From Anywhere On Your Mac Through Quick Entry", 2785159 shortcuts, Mac release notes; fetched 2026-12-24)
A white card: an empty checkbox and the "New To-Do" placeholder, "Notes" under it; bottom right of the card four grey icons: calendar (When), tag (Tags), checklist (Checklist), flag (Deadline). No hint line. Under the card a light grey footer: left the destination ("☐ Inbox" with the list's icon; clicking opens the Move menu, see Move above), right a grey "Cancel" and a blue "Save" rounded button. Article 2249437: "All the shortcuts you are already familiar with from the main app also work in the Quick Entry window" (so ⌘S When, ⇧⌘T tags, ⇧⌘C new checklist, ⇧⌘D deadline, ⇧⌘M move); "In Quick Entry, [Esc] dismisses the pop-over and discards what you've entered"; "Use ⌘Return in Quick Entry to close the pop-over and save your input"; Tab reaches Cancel/Save only with macOS Keyboard Navigation on. Quick Entry ⌃Space, Quick Entry with Autofill ⌃⌥Space (helper app; puts a link to the Safari page, Mail message or Finder file in the notes; can file into lists and headings). Release notes: 3.22.10 "Restored support for Cmd+Return in Quick Entry"; 3.23.x "Fixed a bug where the cursor wouldn't move to the When field in Quick Entry when pressing Cmd+S", "Restored support for Cmd+Delete in Quick Entry's checklists", "an expanded to-do in the Inbox or Quick Entry could shrink when adding a start date or deadline" (so set values grow the card like the to-do card), "you couldn't drag the Quick Entry window by its top edge".
