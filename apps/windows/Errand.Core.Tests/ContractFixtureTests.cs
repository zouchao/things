// 绑定测试：在 C# 侧重放 core/fixtures/contract/*.json，和 Rust 的 contract_fixtures.rs、
// Swift 的 ContractFixtureTests.swift 读同一批文件。样例只用稳定字符串（命令 ID、视图名、错误码）；
// 步骤类型见 contract_fixtures.rs 的文件头。

using System.Reflection;
using System.Text.Json;
using System.Text.RegularExpressions;
using Errand.Core;

namespace Errand.Core.Tests;

public class ContractFixtureTests
{
    public static TheoryData<string> Fixtures()
    {
        var dir = typeof(ContractFixtureTests).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>()
            .Single(a => a.Key == "ContractFixtureDir").Value!;
        var files = Directory.GetFiles(dir, "*.json").Select(Path.GetFileName).Order(StringComparer.Ordinal).ToArray();
        if (files.Length == 0) throw new InvalidOperationException($"no fixtures in {dir}");
        var data = new TheoryData<string>();
        foreach (var file in files) data.Add(file!);
        return data;
    }

    [Theory]
    [MemberData(nameof(Fixtures))]
    public void ContractFixtureReplays(string file)
    {
        var dir = typeof(ContractFixtureTests).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>()
            .Single(a => a.Key == "ContractFixtureDir").Value!;
        using var doc = JsonDocument.Parse(File.ReadAllText(Path.Combine(dir, file)));
        var replayer = new Replayer(file, doc.RootElement);
        replayer.Run();
        // N57 语义核对：设了 ERRAND_CONTRACT_TRACE=<目录> 就把这一份 fixture 的执行轨迹写进去，
        // 类型化前后各跑一次、逐字节对照（scripts/contract-trace.sh）。不设时什么都不写。
        var traceDir = Environment.GetEnvironmentVariable("ERRAND_CONTRACT_TRACE");
        if (!string.IsNullOrEmpty(traceDir))
        {
            Directory.CreateDirectory(traceDir);
            File.WriteAllLines(Path.Combine(traceDir, file + ".trace"), replayer.Trace);
        }
    }

    private sealed class Replayer(string name, JsonElement fixture)
    {
        private readonly Dictionary<string, string> _aliases = new();
        /// 模拟的系统待触发预约（C4 的 plan_reminders 步骤）。
        private readonly List<FfiPendingReminder> _system = new();

        /// 执行轨迹（N57 语义核对）：命令 ID、outcome、变更通知、错误码，一步一行。
        private readonly List<string> _trace = new();
        /// ID 是随机 UUID：按首次出现顺序换成 id1、id2…，两次运行才可比。
        private readonly Dictionary<string, string> _idNames = new();

        public IReadOnlyList<string> Trace => _trace;

        private static readonly Regex IdPattern =
            new("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", RegexOptions.Compiled);

        private void Note(string line) => _trace.Add(IdPattern.Replace(line, m =>
        {
            if (!_idNames.TryGetValue(m.Value, out var name))
            {
                name = $"id{_idNames.Count + 1}";
                _idNames[m.Value] = name;
            }
            return name;
        }));

        private static string List(IEnumerable<string> items) => "[" + string.Join(",", items) + "]";

        /// N58：输出 record 的字段也要进轨迹，否则「输出字段类型化」证明不了语义不变。
        /// 类型化前这些读的是 String，类型化后由枚举投影回同样的字符串，写出的行逐字节相同。
        private static readonly string[] RowFields =
        [
            "id", "kind", "title", "notes", "status", "start_bucket", "start_date", "evening",
            "deadline", "reminder_time", "area_id", "project_id", "heading_id", "container_title",
            "closed_day", "logged", "trashed", "in_today", "overdue", "repeat_kind", "repeat_rule_id",
            "repeat_template_id", "occurrence_date", "tag_ids", "inherited_tag_ids",
            "checklist_done", "checklist_total",
        ];

        private void NoteRow(string where, FfiItemRow r) =>
            Note($"  {where} " + string.Join(" ", RowFields.Select(f => $"{f}={Field(r, f) ?? "-"}")));

        private void NoteSection(string where, FfiSection s)
        {
            var f = TypedOutputs.Flat(s.Kind);
            Note($"  {where} kind={f.Kind} date={f.Date ?? "-"} heading_id={f.HeadingId ?? "-"}" +
                $" heading_title={f.HeadingTitle ?? "-"} container_id={f.ContainerId ?? "-"}" +
                $" container_title={f.ContainerTitle ?? "-"} container_evening={B(f.ContainerEvening)}");
            var i = 0;
            foreach (var r in s.Rows) NoteRow($"{where} row {i++}", r);
        }

        private void NoteSections(FfiSection[] sections)
        {
            var i = 0;
            foreach (var s in sections) NoteSection($"section {i++}", s);
        }

        public void Run()
        {
            var clock = fixture.GetProperty("clock");
            using var core = ErrandCore.OpenInMemory(Str(clock, "day"), Str(clock, "time"));
            var recorder = new Recorder();
            core.Subscribe(recorder);

            var n = 0;
            foreach (var step in fixture.GetProperty("steps").EnumerateArray())
            {
                var at = $"{name} step {n++}";
                var before = recorder.Count;
                var failed = false;
                Note($"step {n - 1} {step.EnumerateObject().First().Name}");
                if (step.TryGetProperty("do", out var action))
                    failed = Do(core, step, action, at);
                else if (step.TryGetProperty("query", out var view))
                    CheckRows(core.Query(TypedInputs.View(view.GetString()!)), step.GetProperty("expect_rows"), at);
                else if (step.TryGetProperty("view", out var key))
                {
                    var viewKey = Resolve(key.GetString()!);
                    // 「有截止日期」（N17）、「明天」、某一天、「笔记」、「已归档项目」（N34）不是视图键：前者有自己的查询，后几个走列表页。
                    var sections = viewKey switch
                    {
                        "deadlines" => core.Deadlines(),
                        "tomorrow" or "notes" or "logged_projects" => core.ListPage(TypedInputs.PageKey(viewKey), Array.Empty<string>(), false).Sections,
                        _ when viewKey.StartsWith("day:") => core.ListPage(TypedInputs.PageKey(viewKey), Array.Empty<string>(), false).Sections,
                        _ => core.View(TypedInputs.ViewKey(viewKey)),
                    };
                    if (step.TryGetProperty("expect_rows_where", out var filter))
                        CheckDates(sections, filter, step, at);
                    else
                        CheckSections(sections, step.GetProperty("expect_sections"), at);
                }
                else if (step.TryGetProperty("reschedule_question", out var redate))
                {
                    var q = core.RescheduleQuestion(Resolve(redate.GetProperty("ids")), RescheduleTo(redate));
                    var want = step.GetProperty("expect_question");
                    Assert.True((want.ValueKind == JsonValueKind.Null) == (q is null), $"{at}: question {q}");
                    if (q is not null)
                        Note($"  question template={q.TemplateId} title={q.Title} from={q.From} to={q.To} occurrence_after={q.OccurrenceAfter}");
                    if (q is not null)
                        Same(new[] { "template_id", "title", "from", "to", "occurrence_after" }.Select(k => Resolve(Str(want, k))).ToArray(),
                            [q.TemplateId, q.Title, q.From, q.To, q.OccurrenceAfter], $"{at}: question");
                }
                else if (step.TryGetProperty("item", out var itemId))
                {
                    var row = core.Item(Resolve(itemId.GetString()!));
                    NoteRow("item", row);
                    foreach (var field in step.GetProperty("expect_item").EnumerateObject())
                    {
                        var got = Field(row, field.Name);
                        var w = Expected(field.Value);
                        Assert.True(w == got, $"{at}: item {field.Name} = {got ?? "null"}, expected {w ?? "null"}");
                    }
                }
                else if (step.TryGetProperty("expect_history", out var history))
                {
                    var h = core.History();
                    Assert.True(history.GetProperty("can_undo").GetBoolean() == h.CanUndo, $"{at}: can_undo");
                    Assert.True(history.GetProperty("can_redo").GetBoolean() == h.CanRedo, $"{at}: can_redo");
                    Assert.True(history.GetProperty("undo_label").GetString() == h.UndoLabel, $"{at}: undo_label {h.UndoLabel}");
                    Assert.True(history.GetProperty("redo_label").GetString() == h.RedoLabel, $"{at}: redo_label {h.RedoLabel}");
                }
                else if (step.TryGetProperty("sidebar", out var sidebarWant))
                {
                    var sidebar = core.Sidebar();
                    foreach (var field in sidebarWant.EnumerateObject())
                    {
                        var got = field.Name == "today_due"
                            ? sidebar.TodayDue
                            : field.Name == "inbox_due" ? sidebar.InboxDue
                            : sidebar.Counts.FirstOrDefault(c => c.View == field.Name)?.Count ?? 0;
                        Assert.True(field.Value.GetUInt64() == got, $"{at}: sidebar {field.Name} {got}");
                    }
                }
                else if (step.TryGetProperty("open_children", out var list))
                {
                    var got = core.OpenChildren(Resolve(list.GetProperty("ids")));
                    Assert.True(step.GetProperty("expect").GetUInt64() == got, $"{at}: open_children {got}");
                }
                else if (step.TryGetProperty("plan_reminders", out var input))
                {
                    var plan = core.PlanReminders(Str(input, "now"), new FfiTimeZone(0, []),
                        input.GetProperty("capacity").GetUInt64(), _system.ToArray());
                    CheckPlan(plan, step, at);
                    HandToSystem(plan, input.TryGetProperty("accept", out var accept) ? accept.GetInt32() : int.MaxValue);
                }
                else if (step.TryGetProperty("date_candidates", out var candidateInput))
                {
                    var candidates = core.ParseDateCandidates(Str(candidateInput, "text"), TypedInputs.CandidateMode(Str(candidateInput, "mode")),
                        candidateInput.TryGetProperty("day_first", out var dayFirst) && dayFirst.GetBoolean());
                    CheckCandidates(candidates, step, at);
                }
                else if (step.TryGetProperty("save_window_layout", out var windows))
                    core.SaveWindowLayout(windows.EnumerateArray().Select(w => new FfiWindowState(
                        Resolve(Str(w, "view")), w.GetProperty("x").GetDouble(), w.GetProperty("y").GetDouble(),
                        w.GetProperty("width").GetDouble(), w.GetProperty("height").GetDouble(),
                        w.GetProperty("screen").ValueKind == JsonValueKind.Null ? null : w.GetProperty("screen").GetString(),
                        w.GetProperty("sidebar_hidden").GetBoolean(), w.GetProperty("sidebar_width").GetDouble())).ToArray());
                else if (step.TryGetProperty("window_layout", out _))
                {
                    var got = core.WindowLayout();
                    var want = step.GetProperty("expect_windows").EnumerateArray().ToArray();
                    Assert.True(got.Length == want.Length, $"{at}: {got.Length} windows, expected {want.Length}");
                    for (var i = 0; i < want.Length; i++)
                        foreach (var field in want[i].EnumerateObject())
                        {
                            var g = got[i];
                            var ok = field.Name switch
                            {
                                "view" => Resolve(field.Value.GetString()!) == g.View,
                                "x" => field.Value.GetDouble() == g.X,
                                "y" => field.Value.GetDouble() == g.Y,
                                "width" => field.Value.GetDouble() == g.Width,
                                "height" => field.Value.GetDouble() == g.Height,
                                "screen" => (field.Value.ValueKind == JsonValueKind.Null ? null : field.Value.GetString()) == g.Screen,
                                "sidebar_hidden" => field.Value.GetBoolean() == g.SidebarHidden,
                                "sidebar_width" => field.Value.GetDouble() == g.SidebarWidth,
                                _ => throw new Xunit.Sdk.XunitException($"{at}: unknown window field {field.Name}"),
                            };
                            Assert.True(ok, $"{at}: window {i} {field.Name}");
                        }
                }
                else if (step.TryGetProperty("set_group_today", out var groupToday))
                    core.SetGroupToday(groupToday.GetBoolean());
                else if (step.TryGetProperty("sidebar_order", out var order))
                {
                    var sidebar = core.Sidebar();
                    var got = sidebar.Projects.Where(p => p.AreaId == null).Select(p => p.Id).ToList();
                    foreach (var a in sidebar.Areas)
                    {
                        got.Add(a.Id);
                        got.AddRange(sidebar.Projects.Where(p => p.AreaId == a.Id).Select(p => p.Id));
                    }
                    Same(Resolve(order), got.ToArray(), $"{at}: sidebar order");
                }
                else if (step.TryGetProperty("sidebar_area", out var areaId))
                {
                    var area = core.Sidebar().Areas.First(x => x.Id == Resolve(areaId.GetString()!));
                    Same(Resolve(step.GetProperty("expect_tag_ids")), area.TagIds, $"{at}: area tags");
                }
                else if (step.TryGetProperty("list_page", out var pageInput))
                {
                    // N44: `ids` is the special list's member set (in the given order);
                    // `tags` is an AND filter, `tag` a single one.
                    var pageKey = pageInput.TryGetProperty("ids", out var members)
                        ? new FfiPageKey.Items(members.EnumerateArray().Select(x => Resolve(x.GetString()!)).ToArray())
                        : TypedInputs.PageKey(Resolve(Str(pageInput, "key")));
                    var tags = pageInput.TryGetProperty("tags", out var many)
                        ? Resolve(many).ToArray()
                        : pageInput.TryGetProperty("tag", out var t)
                            ? new[] { Resolve(t.GetString()!) }
                            : Array.Empty<string>();
                    var page = core.ListPage(pageKey, tags, false);
                    NoteSections(page.Sections);
                    Note($"  page titles={List(page.Sections.SelectMany(x => x.Rows).Select(r => r.Title))} tags={List(page.Tags)}");
                    if (step.TryGetProperty("expect_titles", out var titles))
                        Same(titles.EnumerateArray().Select(x => x.GetString()!).ToArray(),
                            page.Sections.SelectMany(x => x.Rows).Select(r => r.Title).ToArray(), $"{at}: page rows");
                    if (step.TryGetProperty("expect_tags", out var pageTags))
                        Same(Resolve(pageTags), page.Tags, $"{at}: page tags");
                }
                else if (step.TryGetProperty("set_log_mode", out var mode))
                    core.SetLogMode(TypedInputs.LogMode(mode.GetString()!));
                else if (step.TryGetProperty("set_today", out var day))
                    core.SetToday(day.GetString()!);
                else if (step.TryGetProperty("system_event", out var ev))
                {
                    var report = core.NotifySystemEvent(TypedInputs.SystemEvent(ev.GetString()!));
                    if (step.TryGetProperty("expect_report", out var want))
                        foreach (var field in want.EnumerateObject())
                        {
                            var ok = field.Name switch
                            {
                                "day_changed" => field.Value.GetBoolean() == report.DayChanged,
                                "previous_day" => field.Value.GetString() == report.PreviousDay,
                                "today" => field.Value.GetString() == report.Today,
                                "archived" => Resolve(field.Value).SequenceEqual(report.Archived),
                                "generated" => Resolve(field.Value).SequenceEqual(report.Generated),
                                "generated_count" => field.Value.GetInt32() == report.Generated.Length,
                                _ => throw new Xunit.Sdk.XunitException($"{at}: unknown report field {field.Name}"),
                            };
                            Assert.True(ok, $"{at}: report {field.Name}");
                        }
                }
                else if (step.TryGetProperty("find", out var findInput))
                {
                    var found = core.FindItems(FindQuery(findInput));
                    Note($"  find ids={List(found)}");
                    Same(Resolve(step.GetProperty("expect_ids")), found, $"{at}: find");
                }
                else
                    Assert.Fail($"{at}: unknown step");
                CheckChanges(step, recorder.Snapshot().Skip(before).Select(c => c.Change).ToArray(), failed, at);
            }
        }

        /// 执行一条命令；返回是否按预期失败。
        private bool Do(ErrandCore core, JsonElement step, JsonElement action, string at)
        {
            FfiOutcome outcome;
            try
            {
                outcome = Perform(core, action, at);
            }
            catch (FfiException.Failed err)
            {
                Note($"  cmd {Str(action, "command")} error={err.code} retryable={(err.retryable ? 1 : 0)}");
                Assert.True(step.TryGetProperty("expect_error", out var want), $"{at}: unexpected error {err.code}: {err.message}");
                Assert.True(Str(want, "code") == err.code, $"{at}: error code `{err.code}`, expected `{Str(want, "code")}`");
                Assert.True(want.GetProperty("retryable").GetBoolean() == err.retryable, $"{at}: retryable = {err.retryable}");
                return true;
            }
            Note($"  cmd {Str(action, "command")} created={outcome.CreatedId ?? "-"} unchanged={(outcome.Unchanged ? 1 : 0)}" +
                $" rev={outcome.Change.Revision} ids={List(outcome.Change.Ids)} views={List(outcome.Change.Views.Select(TypedOutputs.Spelling))} lists={List(outcome.Change.Lists.Select(TypedOutputs.Key))}");
            Assert.False(step.TryGetProperty("expect_error", out _), $"{at}: expected an error, command succeeded");
            if (step.TryGetProperty("save_created_as", out var alias))
                _aliases[alias.GetString()!] = outcome.CreatedId ?? throw new Xunit.Sdk.XunitException($"{at}: command created nothing");
            if (step.TryGetProperty("expect_no_change", out _))
                Assert.True(outcome.Unchanged, $"{at}: expected no change");
            return false;
        }

        /// 模拟的系统：先取消、再按同一标识符更新、再补；新增超过 `accept` 的被拒（权限被拒时为 0）。
        private void HandToSystem(FfiReminderPlan plan, int accept)
        {
            _system.RemoveAll(p => plan.Remove.Contains(p.Key));
            foreach (var e in plan.Update)
            {
                var i = _system.FindIndex(p => p.Key == e.Key);
                if (i >= 0) _system[i] = new FfiPendingReminder(e.Key, e.Fire, e.Title);
            }
            foreach (var e in plan.Add.Take(accept)) _system.Add(new FfiPendingReminder(e.Key, e.Fire, e.Title));
        }

        private static string? EntryField(FfiReminderEntry e, string field) => field switch
        {
            "key" => e.Key, "item_id" => e.ItemId, "template_id" => e.TemplateId, "rule_id" => e.RuleId,
            "occurrence_date" => e.OccurrenceDate, "title" => e.Title, "fire" => e.Fire, "fire_utc" => e.FireUtc,
            _ => throw new Xunit.Sdk.XunitException($"unknown plan entry field {field}"),
        };

        private void CheckPlan(FfiReminderPlan plan, JsonElement step, string at)
        {
            foreach (var field in step.GetProperty("expect_plan").EnumerateObject())
            {
                var where = $"{at}: plan {field.Name}";
                switch (field.Name)
                {
                    case "add" or "update":
                        var entries = field.Name == "add" ? plan.Add : plan.Update;
                        Assert.True(field.Value.GetArrayLength() == entries.Length,
                            $"{where} [{string.Join(", ", entries.Select(e => e.Key))}], expected {field.Value.GetArrayLength()}");
                        var i = 0;
                        foreach (var (e, w) in entries.Zip(field.Value.EnumerateArray()))
                        {
                            foreach (var f in w.EnumerateObject())
                            {
                                var got = EntryField(e, f.Name);
                                var want = Expected(f.Value);
                                Assert.True(want == got, $"{where}[{i}].{f.Name} = {got ?? "null"}, expected {want ?? "null"}");
                            }
                            i++;
                        }
                        break;
                    case "remove": Same(Resolve(field.Value), plan.Remove, where); break;
                    case "beyond_capacity_at_least": Assert.True(plan.BeyondCapacity >= field.Value.GetUInt64(), where); break;
                    default:
                        string? actual = field.Name switch
                        {
                            "desired_count" => plan.DesiredCount.ToString(), "covered" => plan.Covered.ToString(),
                            "uncovered_count" => plan.UncoveredCount.ToString(), "earliest_uncovered" => plan.EarliestUncovered,
                            "beyond_capacity" => plan.BeyondCapacity.ToString(), "earliest_beyond_capacity" => plan.EarliestBeyondCapacity,
                            "missed_count" => plan.MissedCount.ToString(), "earliest_missed" => plan.EarliestMissed,
                            _ => throw new Xunit.Sdk.XunitException($"{at}: unknown plan field {field.Name}"),
                        };
                        var expected = Expected(field.Value);
                        Assert.True(expected == actual, $"{where} = {actual ?? "null"}, expected {expected ?? "null"}");
                        break;
                }
            }
            if (step.TryGetProperty("save_added_keys_as", out var names))
                foreach (var (name, e) in names.EnumerateArray().Zip(plan.Add))
                    _aliases[name.GetString()!] = e.Key;
        }

        /// 失败的命令不广播；`expect_change` 恰好一次；`expect_no_change` 一次都没有。
        private void CheckChanges(JsonElement step, FfiChange[] got, bool failed, string at)
        {
            foreach (var c in got)
                Note($"  notify rev={c.Revision} ids={List(c.Ids)} views={List(c.Views.Select(TypedOutputs.Spelling))} lists={List(c.Lists.Select(TypedOutputs.Key))}");
            if (failed || step.TryGetProperty("expect_no_change", out _))
            {
                Assert.True(got.Length == 0, $"{at}: {got.Length} change notifications, expected none");
                return;
            }
            if (!step.TryGetProperty("expect_change", out var expected)) return;
            Assert.True(got.Length == 1, $"{at}: {got.Length} change callbacks, expected 1");
            var change = got[0];
            if (expected.TryGetProperty("revision", out var revision))
                Assert.True(revision.GetUInt64() == change.Revision, $"{at}: revision {change.Revision}, expected {revision}");
            if (expected.TryGetProperty("ids", out var ids))
                Same(Resolve(ids), change.Ids, $"{at}: change ids");
            // N59：views/lists 类型化了，样例与轨迹仍是字符串基：投影回原来的拼写再比。
            // derived 是核心新给的扇出结果，类型化前的轨迹里没有，不写进轨迹。
            Same(Resolve(expected.GetProperty("views")), change.Views.Select(TypedOutputs.Spelling).ToArray(), $"{at}: change views");
            if (expected.TryGetProperty("lists", out var lists))
                Same(Resolve(lists), change.Lists.Select(TypedOutputs.Key).ToArray(), $"{at}: change lists");
        }

        /// N43 的 Find Items：字段同 `FfiFindQuery`，`*_from` / `*_to` 是区间两端。
        private FfiFindQuery FindQuery(JsonElement a)
        {
            string? Opt(string key) => a.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? Resolve(v.GetString()!) : null;
            bool? Flag(string key) => a.TryGetProperty(key, out var v) && (v.ValueKind == JsonValueKind.True || v.ValueKind == JsonValueKind.False) ? v.GetBoolean() : null;
            long? Stamp(string key) => a.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetInt64() : null;
            return new FfiFindQuery(
                Opt("kind") is { } kind ? TypedInputs.FindKind(kind) : null, Opt("title"), Opt("notes"), Opt("parent_id"), Flag("is_inbox"),
                Opt("start") is { } start ? TypedInputs.FindStart(start) : null, Opt("start_date"), Flag("evening"), Opt("reminder_from"), Opt("reminder_to"),
                Opt("deadline"), Opt("tag"), Opt("all_matching_tags"), Opt("status") is { } status ? TypedInputs.ItemStatus(status) : null,
                Stamp("completion_from"), Stamp("completion_to"), Flag("is_logged"),
                Stamp("creation_from"), Stamp("creation_to"), Stamp("modification_from"), Stamp("modification_to"),
                Opt("id"), Opt("sort") is { } sort ? TypedInputs.FindSort(sort) : null,
                a.TryGetProperty("limit", out var limit) ? (uint)limit.GetInt32() : 500u);
        }

        /// 按稳定命令 ID 分派到 `Execute`。
        private FfiOutcome Perform(ErrandCore core, JsonElement a, string at)
        {
            string Text(string key) => Opt(key) ?? "";
            string? Opt(string key) => a.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? Resolve(v.GetString()!) : null;
            string[] Ids() => Resolve(a.GetProperty("ids"));
            var id = Str(a, "command");
            FfiCommand command;
            switch (id)
            {
                case "todo.create" when new[] { "parse_title", "when", "deadline", "list", "ignored", "tags" }.Any(k => a.TryGetProperty(k, out _)):
                    // C2：带自然语言或外部入口字段的新建走 QuickEntry。
                    command = new FfiCommand.QuickEntry(Text("title"), Text("notes"), Opt("when"), Opt("deadline"), Opt("list"),
                        a.TryGetProperty("parse_title", out var parse) && parse.GetBoolean(),
                        a.TryGetProperty("ignored", out var ignored) ? Resolve(ignored) : [],
                        a.TryGetProperty("tags", out var tags) ? Resolve(tags) : [], [], []);
                    break;
                case "todo.create" when Opt("target") is null:
                    // A0：没有目标时走收件箱新建。
                    var created = core.CreateTodo(Text("title"));
                    return new FfiOutcome(created, false, new FfiChange(0, [created], [], [], []));
                case "todo.create": command = new FfiCommand.Create(Text("title"), Text("notes"), TypedInputs.CreateTarget(Opt("target")!), Opt("after")); break;
                case "note.create": command = new FfiCommand.CreateNote(Text("title"), Text("notes"), TypedInputs.CreateTarget(Text("target")), Opt("after")); break;
                case "project.create" when a.TryGetProperty("ids", out _): command = new FfiCommand.CreateProjectWith(Text("title"), Ids()); break;
                case "project.create": command = new FfiCommand.CreateProject(Text("title"), Text("notes"), Opt("area")); break;
                case "todo.complete" or "todo.cancel" when a.TryGetProperty("remaining", out var remaining):
                    // 带剩余子项处理的关闭（requirements §2.3 末尾）；`remaining` 为 null 表示没选。
                    command = new FfiCommand.Close(Ids(), TypedInputs.ItemStatus(id == "todo.cancel" ? "canceled" : "completed"),
                        TypedInputs.Remaining(remaining.ValueKind == JsonValueKind.String ? remaining.GetString() : null));
                    break;
                case "todo.complete": command = new FfiCommand.Complete(Ids()); break;
                case "checklist.add":
                    command = new FfiCommand.AddChecklist(Text("item"), Opt("after"),
                        a.GetProperty("titles").EnumerateArray().Select(t => t.GetString()!).ToArray());
                    break;
                case "checklist.toggle": command = new FfiCommand.ToggleChecklist(Text("id")); break;
                case "tag.create" when a.TryGetProperty("ids", out _): command = new FfiCommand.CreateTagOn(Text("title"), Ids()); break;
                case "tag.create": command = new FfiCommand.CreateTag(Text("title"), Opt("parent")); break;
                case "tags.edit": command = new FfiCommand.SetTags(Ids(), Resolve(a.GetProperty("add")), Resolve(a.GetProperty("remove"))); break;
                case "todo.cancel": command = new FfiCommand.Cancel(Ids()); break;
                case "todo.reopen": command = new FfiCommand.Reopen(Ids()); break;
                case "reminder.set": command = new FfiCommand.SetReminder(Ids(), Text("time")); break;
                case "reminder.clear": command = new FfiCommand.ClearReminder(Ids()); break;
                case "repeat.materialise": command = new FfiCommand.MaterialiseOccurrence(Text("id"), Text("date")); break;
                case "repeat.reschedule": command = new FfiCommand.RescheduleRule(Ids(), RescheduleTo(a)); break;
                case "when.next_day": command = new FfiCommand.ShiftWhen(Ids(), FfiDayStep.NextDay); break;
                case "when.today": command = new FfiCommand.SetWhen(Ids(), new FfiWhenInput.Today()); break;
                case "when.evening": command = new FfiCommand.SetWhen(Ids(), new FfiWhenInput.Evening()); break;
                case "when.anytime": command = new FfiCommand.SetWhen(Ids(), new FfiWhenInput.Anytime()); break;
                case "when.someday": command = new FfiCommand.SetWhen(Ids(), new FfiWhenInput.Someday()); break;
                case "area.create": command = new FfiCommand.CreateArea(Text("title")); break;
                case "heading.move": command = new FfiCommand.MoveHeading(Text("id"), Text("project")); break;
                case "area.rename": command = new FfiCommand.RenameArea(Text("id"), Text("title")); break;
                case "area.delete": command = new FfiCommand.DeleteArea(Text("id")); break;
                case "area.reorder": command = new FfiCommand.ReorderArea(Text("id"), Opt("after"), Opt("before")); break;
                case "project.reorder": command = new FfiCommand.ReorderProject(Text("id"), Opt("area"), Opt("after"), Opt("before")); break;
                case "project.duplicate": command = new FfiCommand.DuplicateProject(Text("id")); break;
                case "todo.convert": command = new FfiCommand.ConvertTodo(Ids()); break;
                case "todo.convert_to_note": command = new FfiCommand.ConvertToNote(Ids()); break;
                case "note.convert_to_todo": command = new FfiCommand.ConvertToTodo(Ids()); break;
                case "todo.duplicate": command = new FfiCommand.Duplicate(Ids()); break;
                case "todo.delete_forever": command = new FfiCommand.DeleteForever(Ids()); break;
                case "todo.set_completion_date": command = new FfiCommand.SetCompletionDate(Ids(), a.GetProperty("at").GetInt64(), Text("day")); break;
                case "todo.set_creation_date": command = new FfiCommand.SetCreationDate(Ids(), a.GetProperty("at").GetInt64()); break;
                case "heading.create": command = new FfiCommand.CreateHeading(Text("project"), Text("title")); break;
                case "todo.reorder": command = new FfiCommand.Reorder(Ids(), TypedInputs.OrderList(Text("list")), Opt("after"), Opt("before")); break;
                case "todo.delete": command = new FfiCommand.Delete(Ids()); break;
                case "todo.restore": command = new FfiCommand.Restore(Ids(), Opt("to") is { } to ? TypedInputs.ListTarget(to) : null); break;
                case "todo.log_completed": command = new FfiCommand.LogCompleted(); break;
                case "when.set": command = new FfiCommand.SetWhen(Ids(), new FfiWhenInput.On(Opt("date") ?? throw new Xunit.Sdk.XunitException($"{at}: when.set needs a date"))); break;
                case "repeat.set" or "repeat.edit":
                    long? lead = a.TryGetProperty("lead_days", out var l) ? l.GetInt64() : null;
                    var spec = new FfiRepeatSpec(TypedInputs.RepeatMode(Text("mode")), Text("rrule"), Opt("anchor"), lead, Opt("reminder_time"));
                    command = id == "repeat.set" ? new FfiCommand.SetRepeat(Text("id"), spec) : new FfiCommand.EditRepeat(Text("id"), spec);
                    break;
                case "repeat.pause": command = new FfiCommand.PauseRepeat(Ids()); break;
                case "repeat.resume": command = new FfiCommand.ResumeRepeat(Ids(), Opt("next")); break;
                case "repeat.stop": command = new FfiCommand.StopRepeat(Ids()); break;
                case "repeat.create_next": command = new FfiCommand.CreateNextOccurrence(Text("id")); break;
                case "repeat.skip": command = new FfiCommand.SkipOccurrence(Text("id"), Text("date")); break;
                case "repeat.complete_occurrence": command = new FfiCommand.CompleteOccurrence(Text("id"), Text("date")); break;
                case "when.jump_start": command = new FfiCommand.JumpStart(Ids(), Text("text")); break;
                case "edit.paste": command = new FfiCommand.CreateTodos(Text("text"), TypedInputs.CreateTarget(Text("target")), Opt("after")); break;
                case "edit.undo": command = new FfiCommand.Undo(); break;
                case "edit.redo": command = new FfiCommand.Redo(); break;
                default: throw new Xunit.Sdk.XunitException($"{at}: unknown command id `{id}`");
            }
            Assert.True(ErrandFfiMethods.CommandId(command) == id, $"{at}: command id");
            return core.Execute(command, []);
        }

        /// N27：改到哪一天，`date`、`text`、`step` 或 `when`。
        private static FfiRescheduleTo RescheduleTo(JsonElement a)
        {
            if (a.TryGetProperty("date", out var day)) return new FfiRescheduleTo.When(new FfiWhenInput.On(day.GetString()!));
            if (a.TryGetProperty("text", out var text)) return new FfiRescheduleTo.Text(text.GetString()!);
            if (a.TryGetProperty("step", out var by)) return new FfiRescheduleTo.Step(TypedInputs.DayStep(by.GetString()!));
            return new FfiRescheduleTo.When(TypedInputs.WhenInput(Str(a, "when"), null));
        }

        private void CheckRows(FfiTodoRow[] rows, JsonElement expected, string at)
        {
            Assert.True(expected.GetArrayLength() == rows.Length, $"{at}: {rows.Length} rows, expected {expected.GetArrayLength()}");
            var n = 0;
            foreach (var (got, want) in rows.Zip(expected.EnumerateArray()))
            {
                Note($"  query row {n++} id={got.Id} title={got.Title} status={TypedOutputs.Spelling(got.Status)} closed_day={got.ClosedDay ?? "-"}");
                var fields = new (string Name, string? Want, string? Got)[]
                {
                    ("id", Resolve(Str(want, "id")), got.Id),
                    ("title", Str(want, "title"), got.Title),
                    ("status", Str(want, "status"), TypedOutputs.Spelling(got.Status)),
                    ("closed_day", want.GetProperty("closed_day").GetString(), got.ClosedDay),
                };
                foreach (var (field, w, g) in fields)
                    Assert.True(w == g, $"{at}: row {field} `{g ?? "null"}`, expected `{w ?? "null"}`");
            }
        }

        private void CheckSections(FfiSection[] sections, JsonElement expected, string at)
        {
            Assert.True(expected.GetArrayLength() == sections.Length, $"{at}: {sections.Length} sections, expected {expected.GetArrayLength()}");
            var i = 0;
            foreach (var (section, want) in sections.Zip(expected.EnumerateArray()))
            {
                var where = $"{at}: section {i++}";
                NoteSection($"section {i - 1}", section);
                var flat = TypedOutputs.Flat(section.Kind);
                Assert.True(Str(want, "kind") == flat.Kind, $"{where} kind {flat.Kind}");
                var date = want.TryGetProperty("date", out var d) ? d.GetString() : null;
                Assert.True(date == flat.Date, $"{where} date {flat.Date}");
                // F1：领域、项目分组带 container_id / container_title。
                if (want.TryGetProperty("container_id", out var cid))
                    Assert.True(Resolve(cid.GetString()!) == flat.ContainerId, $"{where} container_id {flat.ContainerId}");
                if (want.TryGetProperty("container_title", out var ctitle))
                    Assert.True(ctitle.GetString() == flat.ContainerTitle, $"{where} container_title {flat.ContainerTitle}");
                if (want.TryGetProperty("container_evening", out var cevening))
                    Assert.True(cevening.GetBoolean() == flat.ContainerEvening, $"{where} container_evening {flat.ContainerEvening}");
                var rows = want.GetProperty("rows");
                Assert.True(rows.GetArrayLength() == section.Rows.Length,
                    $"{where} rows [{string.Join(", ", section.Rows.Select(r => r.Id))}], expected {rows.GetArrayLength()}");
                foreach (var (row, fields) in section.Rows.Zip(rows.EnumerateArray()))
                    foreach (var field in fields.EnumerateObject())
                    {
                        var got = Field(row, field.Name);
                        var w = Expected(field.Value);
                        Assert.True(w == got, $"{where} row {row.Id} {field.Name} = {got ?? "null"}, expected {w ?? "null"}");
                    }
            }
        }

        /// 按字段筛出的行，按显示顺序比较开始日；可把第一行的 ID 存成别名。
        private void CheckDates(FfiSection[] sections, JsonElement filter, JsonElement step, string at)
        {
            NoteSections(sections);
            var rows = sections.SelectMany(s => s.Rows)
                .Where(r => filter.EnumerateObject().All(f => Field(r, f.Name) == Resolve(f.Value.GetString()!)))
                .ToArray();
            Note($"  dates {List(rows.Select(r => $"{r.Id}:{r.StartDate ?? "-"}"))}");
            var want = step.GetProperty("expect_dates").EnumerateArray().Select(d => d.GetString()).ToArray();
            Same(want!, rows.Select(r => r.StartDate ?? "").ToArray(), $"{at}: rows where {filter}");
            if (step.TryGetProperty("save_first_id_as", out var alias))
                _aliases[alias.GetString()!] = rows.FirstOrDefault()?.Id ?? throw new Xunit.Sdk.XunitException($"{at}: no row to save");
        }
        private string? Expected(JsonElement value) => value.ValueKind switch
        {
            JsonValueKind.String => Resolve(value.GetString()!),
            JsonValueKind.Array => string.Join(",", Resolve(value)),
            JsonValueKind.Null => null,
            JsonValueKind.True => "true",
            JsonValueKind.False => "false",
            _ => value.ToString(),
        };

        /// I3：候选的字段，和 Rust 重放器的 candidate_json 一致。
        private static string? CandidateField(FfiDateCandidate c, string field) => field switch
        {
            "when" => TypedOutputs.Flat(c.When).When, "day" => TypedOutputs.Flat(c.When).Day,
            "time" => c.Time, "label" => TypedOutputs.Flat(c.Label).Label, "text" => c.Text,
            "time_ignored" => B(c.TimeIgnored),
            _ => throw new Xunit.Sdk.XunitException($"unknown candidate field {field}"),
        };

        /// `expect` 逐个比较（个数相同），`expect_first` 只比较第一个列出的字段。
        private void CheckCandidates(FfiDateCandidate[] got, JsonElement step, string at)
        {
            bool Matches(JsonElement want, FfiDateCandidate c) =>
                want.EnumerateObject().All(f => CandidateField(c, f.Name) == Expected(f.Value));
            string Show() => string.Join("; ", got.Select(c =>
                $"{TypedOutputs.Flat(c.When).When} {TypedOutputs.Flat(c.When).Day} {c.Time} {TypedOutputs.Flat(c.Label).Label}"));
            var n = 0;
            foreach (var c in got)
            {
                var (when, day) = TypedOutputs.Flat(c.When);
                var (label, count, unit) = TypedOutputs.Flat(c.Label);
                Note($"  candidate {n++} when={when} day={day ?? "-"} time={c.Time ?? "-"} label={label}" +
                    $" offset_count={count?.ToString() ?? "-"} offset_unit={unit ?? "-"}" +
                    $" text={c.Text} time_ignored={B(c.TimeIgnored)}");
            }
            if (step.TryGetProperty("expect", out var want))
            {
                var items = want.EnumerateArray().ToArray();
                Assert.True(items.Length == got.Length && items.Zip(got).All(p => Matches(p.First, p.Second)),
                    $"{at}: candidates [{Show()}], expected {want}");
            }
            if (step.TryGetProperty("expect_first", out var first))
                Assert.True(got.Length > 0 && Matches(first, got[0]), $"{at}: first candidate [{Show()}], expected {first}");
        }

        /// 行字段的名字与 FfiItemRow / 样例一致。
        private static string? Field(FfiItemRow r, string field) => field switch
        {
            "id" => r.Id, "kind" => TypedOutputs.Spelling(r.Kind), "title" => r.Title, "notes" => r.Notes, "status" => TypedOutputs.Spelling(r.Status),
            "start_bucket" => TypedOutputs.Spelling(r.StartBucket), "start_date" => r.StartDate, "evening" => B(r.Evening),
            "deadline" => r.Deadline, "reminder_time" => r.ReminderTime, "area_id" => r.AreaId, "project_id" => r.ProjectId, "heading_id" => r.HeadingId,
            "container_title" => r.ContainerTitle, "closed_day" => r.ClosedDay, "logged" => B(r.Logged),
            "trashed" => B(r.Trashed), "in_today" => B(r.InToday), "overdue" => B(r.Overdue),
            "repeat_kind" => r.RepeatKind is { } rk ? TypedOutputs.Spelling(rk) : null, "repeat_rule_id" => r.RepeatRuleId,
            "repeat_template_id" => r.RepeatTemplateId, "occurrence_date" => r.OccurrenceDate,
            "tag_ids" => string.Join(",", r.TagIds), "inherited_tag_ids" => string.Join(",", r.InheritedTagIds),
            "checklist_done" => r.ChecklistDone.ToString(),
            "checklist_total" => r.ChecklistTotal.ToString(),
            _ => throw new Xunit.Sdk.XunitException($"unknown row field {field}"),
        };

        private static string B(bool b) => b ? "true" : "false";

        private static void Same(string[] want, string[] got, string what) =>
            Assert.True(want.SequenceEqual(got), $"{what} [{string.Join(", ", got)}], expected [{string.Join(", ", want)}]");

        private string[] Resolve(JsonElement tokens) =>
            tokens.EnumerateArray().Select(t => Resolve(t.GetString()!)).ToArray();

        /// `$a` 换成保存的 ID；`project:$p` 这类键里的别名也换。
        private string Resolve(string token)
        {
            var at = token.IndexOf(":$", StringComparison.Ordinal);
            if (at >= 0 && _aliases.TryGetValue(token[(at + 2)..], out var listId)) return $"{token[..at]}:{listId}";
            return token.StartsWith('$') && _aliases.TryGetValue(token[1..], out var id) ? id : token;
        }

        private static string Str(JsonElement obj, string key) =>
            obj.GetProperty(key).GetString() ?? throw new Xunit.Sdk.XunitException($"`{key}` is not a string");
    }
}
