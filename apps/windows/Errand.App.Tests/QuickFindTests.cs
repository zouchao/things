using System.Collections.Concurrent;
using Errand.App.Commands;
using Errand.App.QuickFind;
using static Errand.App.Tests.QuickFindTesting;

namespace Errand.App.Tests;

internal static class QuickFindTesting
{
    public static readonly Localizer En = new(["en"]), Zh = new(["zh-CN"]);

    public static TaskHit Todo(string id, string title) => new(id, TaskHitKind.Todo, title, IsOpen: true, InTitle: true);
    public static QuickFindDestination Jump(QuickJump jump) => new QuickFindDestination.Jump(jump);
    public static QuickFindDestination List(ListKind kind) => new QuickFindDestination.List(kind);

    public static IReadOnlyList<QuickFindItem> In(this QuickFindModel model, QuickFindSectionKind kind) =>
        model.Sections.FirstOrDefault(s => s.Kind == kind)?.Items ?? [];
    public static IEnumerable<QuickFindDestination> Lists(this QuickFindModel model) =>
        model.In(QuickFindSectionKind.Lists).Select(i => i.Destination);
    public static IEnumerable<QuickFindDestination> Todos(this QuickFindModel model) =>
        model.In(QuickFindSectionKind.Todos).Select(i => i.Destination);
    public static IEnumerable<QuickFindSectionKind> Kinds(this QuickFindModel model) => model.Sections.Select(s => s.Kind);
    public static IEnumerable<QuickJump> Jumps(this QuickFindModel model) =>
        model.Items.Select(i => i.Destination).OfType<QuickFindDestination.Jump>().Select(j => j.Target);

    public static IEnumerable<QuickFindDestination> ListsFor(string query, Localizer localizer)
    {
        var model = new QuickFindModel(localizer);
        model.SetQuery(query, composing: false);
        return model.Lists();
    }
}

/// 快速查找与 Type Travel（T20b、UI17、ui-design.md §5.13）。
/// 译自 apps/macos/Tests/ErrandQuickFindTests/QuickFindModelTests.swift。
public class QuickFindModelTests
{
    // 空查询

    [Fact]
    public void EmptyQueryShowsListsWithShortcutsAndQuickJumps()
    {
        var model = new QuickFindModel(Zh);
        Assert.Equal([QuickFindSectionKind.Lists, QuickFindSectionKind.QuickJump], model.Kinds());
        var lists = model.In(QuickFindSectionKind.Lists);
        Assert.Equal(
            [
                List(ListKind.Inbox), List(ListKind.Today), List(ListKind.Upcoming), List(ListKind.Anytime),
                List(ListKind.Someday), List(ListKind.Logbook), List(ListKind.Trash),
            ],
            lists.Select(i => i.Destination));
        // 提示来自和菜单相同的键位表
        Assert.Equal(["Ctrl+1", "Ctrl+2", "Ctrl+3", "Ctrl+4", "Ctrl+5", "Ctrl+6", "Ctrl+7"], lists.Select(i => i.Shortcut));
        Assert.Equal("收件箱", lists[0].Title);
        Assert.Equal(
            [
                QuickJump.Tomorrow, QuickJump.Deadlines, QuickJump.Repeating, QuickJump.AllProjects, QuickJump.LoggedProjects, QuickJump.Notes,
                // N65：外部源的三页接在笔记后面，设置仍是最后一项。
                QuickJump.Jira, QuickJump.Teams, QuickJump.Calendar, QuickJump.Settings,
            ],
            model.Jumps());
        Assert.Equal(List(ListKind.Inbox), model.Selected?.Destination);
        Assert.Null(model.PendingSearch); // 空查询不问核心
    }

    // 中英文都能匹配快速跳转（§5.13）

    [Fact]
    public void QuickJumpsMatchEnglishAndChineseNamesInEitherUILanguage()
    {
        foreach (var (query, jump) in new[]
                 {
                     ("Tomo", QuickJump.Tomorrow), ("Dead", QuickJump.Deadlines), ("Repe", QuickJump.Repeating), ("Proj", QuickJump.AllProjects),
                     ("notes", QuickJump.Notes), ("笔记", QuickJump.Notes), ("明天", QuickJump.Tomorrow), ("截止", QuickJump.Deadlines),
                 })
            Assert.Contains(Jump(jump), ListsFor(query, Zh));
        Assert.Equal([Jump(QuickJump.LoggedProjects)], ListsFor("Logg", En)); // 日志是 Logb…
    }

    /// N17：用户说「搜索的时候 ddl 也能搜出来」。别名和名字走同一套匹配（大小写、全角不论），两种界面语言都行。
    [Fact]
    public void DeadlinesJumpAnswersItsNamesAndTheDdlAlias()
    {
        foreach (var localizer in new[] { Zh, En })
            Assert.All(["deadline", "deadlines", "Deadlines", "ddl", "DDL", "ｄｄｌ", "截止", "截止日期", "有截止日期"],
                query => Assert.Contains(Jump(QuickJump.Deadlines), ListsFor(query, localizer)));
        var model = new QuickFindModel(Zh);
        model.SetQuery("ddl", composing: false);
        Assert.Equal("有截止日期", model.Items.First(i => i.Destination == Jump(QuickJump.Deadlines)).Title); // 行上还是它自己的名字
        Assert.Equal(Jump(QuickJump.Deadlines), model.Selected?.Destination); // 回车直接打开
        Assert.Equal(new QuickFindDestination.ContinueSearch("ddl"), model.Items[^1].Destination);
    }

    // 日期（N34，Errand 自己的）

    [Fact]
    public void ATypedDateComesFirstAndReturnGoesThere()
    {
        var model = new QuickFindModel(Zh);
        QuickFindDestination day = new QuickFindDestination.Day("2027-01-01");
        var request = model.SetQuery("1/1", composing: false, new TypedDay.Page("2027-01-01", "1月1日 周五"))!;
        Assert.Equal([day], model.Lists());
        Assert.Equal("前往 1月1日 周五", model.Items[0].Title);
        Assert.Equal(day, model.Confirm());
        model.Receive([new TaskHit("p", TaskHitKind.Project, "1/1 发布", IsOpen: true, InTitle: true)], request);
        Assert.Equal([day, new QuickFindDestination.Project("p")], model.Lists()); // 结果到了它还在
        model.SetQuery("1/1 x", composing: false);
        Assert.DoesNotContain(day, model.Items.Select(i => i.Destination));

        var english = new QuickFindModel(En);
        english.SetQuery("1/1", composing: false, new TypedDay.Page("2027-01-01", "Friday, Jan 1"));
        Assert.Equal("Go to Friday, Jan 1", english.Items[0].Title);
    }

    /// 今天、明天的日期就是那两个列表的行，名字也匹配时只有一行。
    [Fact]
    public void TheDatesOfTodayAndTomorrowAreThoseLists()
    {
        foreach (var (text, day, destination) in new (string, TypedDay, QuickFindDestination)[]
                 {
                     ("12/30", new TypedDay.Today(), List(ListKind.Today)), ("today", new TypedDay.Today(), List(ListKind.Today)),
                     ("12/31", new TypedDay.Tomorrow(), Jump(QuickJump.Tomorrow)), ("tomorrow", new TypedDay.Tomorrow(), Jump(QuickJump.Tomorrow)),
                 })
        {
            var model = new QuickFindModel(En);
            model.SetQuery(text, composing: false, day);
            Assert.Equal([destination], model.Lists());
        }
    }

    [Fact]
    public void AliasesDoNotLeakIntoOtherJumps()
    {
        var model = new QuickFindModel(En);
        model.SetQuery("ddl", composing: false);
        Assert.Equal([QuickJump.Deadlines], model.Jumps());
    }

    [Fact]
    public void ListMatchingIgnoresCaseWidthAndAccents() => Assert.Equal(List(ListKind.Inbox), ListsFor("ＩＮＢ", En).First());

    // 分组顺序

    [Fact]
    public void QueryGroupsListsHeadingsTagsTodosThenContinueSearch()
    {
        var model = new QuickFindModel(En);
        var request = model.SetQuery("next", composing: false)!;
        Assert.Equal("next", request.Query);
        model.Receive(
            [
                new("a1", TaskHitKind.Area, "Next Area", IsOpen: true, InTitle: true),
                new("p9", TaskHitKind.Project, "Next Year", IsOpen: true, InTitle: true),
                new("h1", TaskHitKind.Heading, "Next Action Steps", IsOpen: true, InTitle: true, ProjectId: "p1", Container: "Plan"),
                new("t1", TaskHitKind.Tag, "Next", IsOpen: true, InTitle: true),
                Todo("a", "Next step") with { Container = "Work" },
                new("n", TaskHitKind.Note, "Next note", IsOpen: true, InTitle: true),
            ], request);

        Assert.Equal(
            [
                QuickFindSectionKind.Lists, QuickFindSectionKind.Headings, QuickFindSectionKind.Tags, QuickFindSectionKind.Todos,
                QuickFindSectionKind.ContinueSearch,
            ],
            model.Kinds());
        Assert.Equal([new QuickFindDestination.Area("a1"), new QuickFindDestination.Project("p9")], model.Lists()); // 领域和项目属于列表
        Assert.Equal([new QuickFindItem(new QuickFindDestination.Heading("h1", "p1"), "Next Action Steps", Detail: "Plan")],
            model.In(QuickFindSectionKind.Headings));
        Assert.Equal([new QuickFindItem(new QuickFindDestination.Tag("t1"), "Next")], model.In(QuickFindSectionKind.Tags));
        // N38：任务下面灰色的一行是所在的列表；笔记的图标不是复选框。
        Assert.Equal(
            [
                new QuickFindItem(new QuickFindDestination.Todo("a"), "Next step", Detail: "Work"),
                new QuickFindItem(new QuickFindDestination.Todo("n"), "Next note", IsNote: true),
            ],
            model.In(QuickFindSectionKind.Todos));
        Assert.Equal([new QuickFindItem(new QuickFindDestination.ContinueSearch("next"), "Continue Search")],
            model.In(QuickFindSectionKind.ContinueSearch));
    }

    [Fact]
    public void AtMostEightTodosAndContinueSearchIsAlwaysLast()
    {
        var model = new QuickFindModel(En);
        var request = model.SetQuery("zz", composing: false)!;
        model.Receive([.. Enumerable.Range(0, 12).Select(n => Todo($"t{n}", $"zz {n}"))], request);
        Assert.Equal(8, model.Todos().Count());
        Assert.Equal(new QuickFindDestination.ContinueSearch("zz"), model.Items[^1].Destination);
    }

    [Fact]
    public void NoMatchStillOffersContinueSearch()
    {
        var model = new QuickFindModel(En);
        model.Receive([], model.SetQuery("qqqq", composing: false)!);
        Assert.Equal(new QuickFindDestination.ContinueSearch("qqqq"), Assert.Single(model.Items).Destination);
        Assert.Equal(new QuickFindDestination.ContinueSearch("qqqq"), model.Selected?.Destination);
    }

    // 键盘

    [Fact]
    public void ArrowsMoveSelectionAndReturnJumps()
    {
        var model = new QuickFindModel(En);
        model.Receive([Todo("a", "milk"), Todo("b", "milk tea")], model.SetQuery("milk", composing: false)!);
        QuickFindDestination a = new QuickFindDestination.Todo("a"), b = new QuickFindDestination.Todo("b"),
            more = new QuickFindDestination.ContinueSearch("milk");
        Assert.Equal(a, model.Selected?.Destination);
        foreach (var expected in new[] { b, more, more }) // 到头为止
        {
            model.MoveSelection(1);
            Assert.Equal(expected, model.Selected?.Destination);
        }
        model.MoveSelection(-5);
        Assert.Equal(a, model.Selected?.Destination);
        Assert.Equal(a, model.Confirm());
    }

    [Fact]
    public void SelectionFollowsTheSameItemWhenResultsGrow()
    {
        var model = new QuickFindModel(En);
        model.Receive([Todo("a", "to a"), Todo("b", "to b")], model.SetQuery("to", composing: false)!);
        model.MoveSelection(2); // 前两项是今天、明天
        Assert.Equal(new QuickFindDestination.Todo("a"), model.Selected?.Destination);
        model.Receive([Todo("x", "to x"), Todo("a", "to a"), Todo("b", "to b")], model.SetQuery("to", composing: false)!);
        Assert.Equal(new QuickFindDestination.Todo("a"), model.Selected?.Destination);
        // 换了字：回到第一项。
        model.Receive([Todo("x", "to x"), Todo("a", "to a")], model.SetQuery("to ", composing: false)!);
        Assert.Equal(0, model.SelectedIndex);
    }

    // 输入法（UX21、§5.11）

    [Fact]
    public void CompositionDoesNotRefreshResultsUntilItEnds()
    {
        var model = new QuickFindModel(Zh);
        model.Receive([Todo("a", "买猫粮")], model.SetQuery("买", composing: false)!);
        var before = model.Sections;

        Assert.Null(model.SetQuery("买mao", composing: true)); // 选字期间不搜索
        Assert.Equal(before, model.Sections);
        Assert.Null(model.Confirm(composing: true)); // 回车选的是候选字

        Assert.Equal("买猫", model.SetQuery("买猫", composing: false)?.Query);
    }

    // 迟到结果（UX21 后半句）

    [Fact]
    public void LateResultForAnOldQueryIsDropped()
    {
        var model = new QuickFindModel(En);
        var old = model.SetQuery("mi", composing: false)!;
        var latest = model.SetQuery("milk", composing: false)!;
        Assert.True(latest.Sequence > old.Sequence);

        model.Receive([Todo("n", "milk")], latest);
        model.Receive([Todo("o", "mint"), Todo("n", "milk")], old);

        Assert.Equal("milk", model.Query);
        Assert.Equal([new QuickFindDestination.Todo("n")], model.Todos());
    }

    [Fact]
    public void ResultArrivingAfterQueryWasClearedIsDropped()
    {
        var model = new QuickFindModel(En);
        var old = model.SetQuery("milk", composing: false)!;
        Assert.Null(model.SetQuery("", composing: false));
        model.Receive([Todo("n", "milk")], old);
        Assert.Equal([QuickFindSectionKind.Lists, QuickFindSectionKind.QuickJump], model.Kinds());
    }
}

/// N65：快速查找里 Jira／Teams／日历各有单独一页，**只在启用时显示**（N73；模型默认全显示，启用态由应用注入）。
/// 译自 apps/macos/Tests/ErrandQuickFindTests/QuickFindExternalPagesTests.swift。
public class QuickFindExternalPagesTests
{
    private static readonly QuickJump[] Pages = [QuickJump.Jira, QuickJump.Teams, QuickJump.Calendar];

    /// 空查询：三项接在「笔记」后面、「设置」前面（设置仍是最后一项）。
    [Fact]
    public void EmptyQueryListsTheThreePagesAfterNotesAndBeforeSettings()
    {
        Assert.Equal([QuickJump.Notes, .. Pages, QuickJump.Settings], new QuickFindModel(Zh).Jumps().TakeLast(5));
        // 名字两种语言都有（漏翻会显示资源键本身）。
        foreach (var localizer in new[] { Zh, En })
        {
            var items = new QuickFindModel(localizer).In(QuickFindSectionKind.QuickJump);
            Assert.All(Pages, page =>
            {
                Assert.Equal($"jump.{page.ToString().ToLowerInvariant()}", page.ResourceKey);
                var title = items.Single(i => i.Destination == Jump(page)).Title;
                Assert.Equal(localizer[page.ResourceKey], title);
                Assert.NotEqual(page.ResourceKey, title);
                Assert.NotEmpty(title);
            });
        }
        Assert.Equal(("日历", "Calendar"), (Zh["jump.calendar"], En["jump.calendar"]));
    }

    /// 输名字就出对应的快速跳转：中文界面输英文、英文界面输中文都行。折叠照旧：全角、大小写、首尾空白都不影响。
    private static void Finds(params (string Query, QuickJump Page)[] cases)
    {
        foreach (var localizer in new[] { Zh, En })
            Assert.All(cases, c => Assert.Contains(Jump(c.Page), ListsFor(c.Query, localizer)));
    }

    [Fact]
    public void TypingEachNameFindsItsOwnPage() => Finds(
        ("jira", QuickJump.Jira), ("Jira", QuickJump.Jira), ("teams", QuickJump.Teams), ("Teams", QuickJump.Teams),
        ("日历", QuickJump.Calendar), ("calendar", QuickJump.Calendar), ("Calendar", QuickJump.Calendar));

    /// 别名：中英文名都不含的说法（工单／会议／事件）。
    [Fact]
    public void TheAliasesFindThemInBothUILanguages()
    {
        Finds(
            ("工单", QuickJump.Jira), ("会议", QuickJump.Teams), ("事件", QuickJump.Calendar),
            ("issue", QuickJump.Jira), ("meeting", QuickJump.Teams), ("event", QuickJump.Calendar));
        // 别名本身不能是名字里已经有的一段（否则这条别名什么也没加）。
        foreach (var page in Pages)
            foreach (var alias in page.Aliases)
                Assert.All([Zh, En], localizer => Assert.DoesNotContain(TextMatch.Fold(alias), TextMatch.Fold(localizer[page.ResourceKey])));
    }

    [Fact]
    public void TheNewNamesFoldLikeTheOldOnes() => Finds(
        ("ＪＩＲＡ", QuickJump.Jira), ("  Teams  ", QuickJump.Teams), ("ＣＡＬＥＮＤＡＲ", QuickJump.Calendar));

    /// 回车去的就是那一页（不是继续搜索）。
    [Fact]
    public void ReturnConfirmsThePageItself()
    {
        var model = new QuickFindModel(Zh);
        model.SetQuery("会议", composing: false);
        var index = model.Items.ToList().FindIndex(i => i.Destination == Jump(QuickJump.Teams));
        Assert.Equal(Zh["jump.teams"], model.Items[index].Title);
        model.MoveSelection(index);
        Assert.Equal(Jump(QuickJump.Teams), model.Confirm());
        Assert.Null(model.Confirm(composing: true)); // 组字期间不跳转
    }

    /// 原来的七项一个没动：名字、别名、顺序照旧。
    [Fact]
    public void TheExistingJumpsAreUntouched()
    {
        Finds(("ddl", QuickJump.Deadlines), ("Tomo", QuickJump.Tomorrow));
        Assert.All(
            [
                ("明天", QuickJump.Tomorrow), ("截止", QuickJump.Deadlines), ("重复", QuickJump.Repeating), ("所有项目", QuickJump.AllProjects),
                ("已归档", QuickJump.LoggedProjects), ("笔记", QuickJump.Notes), ("设置", QuickJump.Settings),
            ],
            ((string Query, QuickJump Jump) c) => Assert.Contains(Jump(c.Jump), ListsFor(c.Query, Zh)));
        Assert.Equal(
            [QuickJump.Tomorrow, QuickJump.Deadlines, QuickJump.Repeating, QuickJump.AllProjects, QuickJump.LoggedProjects, QuickJump.Notes],
            Enum.GetValues<QuickJump>().Take(6));
        Assert.Equal(QuickJump.Settings, Enum.GetValues<QuickJump>()[^1]);
        Assert.Equal(["ddl"], QuickJump.Deadlines.Aliases);
    }

    // N73 关闭即隐藏

    /// 关掉的来源：空查询、名字、别名都找不到；别的一项不少；打开又回来。
    [Fact]
    public void HiddenJumpsAreNotListedOrMatched()
    {
        foreach (var hidden in Pages)
        {
            var model = new QuickFindModel(Zh);
            model.SetHiddenJumps([hidden]);
            Assert.Equal(Enum.GetValues<QuickJump>().Where(j => j != hidden), model.Jumps());
            foreach (var query in new[] { Zh[hidden.ResourceKey], hidden.ToString() }.Concat(hidden.Aliases))
            {
                model.SetQuery(query, composing: false);
                Assert.DoesNotContain(hidden, model.Jumps());
                model.SetHiddenJumps([]);
                Assert.Contains(hidden, model.Jumps()); // 打开后立刻回来
                model.SetHiddenJumps([hidden]);
            }
        }
    }

    /// 输入日期时「明天」仍是第一项（隐藏外部页不能错位）。
    [Fact]
    public void TypedTomorrowStillWorksWithHiddenJumps()
    {
        var model = new QuickFindModel(Zh);
        model.SetHiddenJumps(Pages);
        model.SetQuery("12/31", composing: false, new TypedDay.Tomorrow());
        Assert.Equal(Jump(QuickJump.Tomorrow), model.Items[0].Destination);
    }

    /// 控制器每次打开、每次换字都问一次启用态；开着面板时也能即时重算。
    [Fact]
    public void TheControllerAsksTheProvider()
    {
        HashSet<QuickJump> on = [];
        var controller = new QuickFindController(Zh, (_, _) => Task.FromResult<IReadOnlyList<TaskHit>>([]),
            isJumpAvailable: jump => !Pages.Contains(jump) || on.Contains(jump));
        controller.Open();
        Assert.Empty(controller.Model.Jumps().Intersect(Pages));
        on = [QuickJump.Jira];
        controller.RefreshJumps();
        Assert.Contains(QuickJump.Jira, controller.Model.Jumps()); // 开着面板时打开集成，立刻出现
        controller.Close();
        on = [QuickJump.Teams];
        controller.Open();
        Assert.Equal([QuickJump.Teams], controller.Model.Jumps().Intersect(Pages));
    }
}

/// 控制器：Type Travel 打开、真异步搜索、旧查询的结果晚到（UX21）。
/// 译自 apps/macos/Tests/ErrandQuickFindTests/QuickFindControllerTests.swift。
public class QuickFindControllerTests
{
    /// 可以控制每次搜索何时返回的假搜索：模拟旧查询最后返回。
    private sealed class GatedSearch
    {
        private readonly ConcurrentDictionary<string, TaskCompletionSource<IReadOnlyList<TaskHit>>> waiting = [];

        public ConcurrentQueue<string> Started { get; } = [];
        /// 搜索用的取消标记：关掉面板要取消它。
        public CancellationToken LastToken { get; private set; }

        public Task<IReadOnlyList<TaskHit>> Search(string query, CancellationToken cancellation)
        {
            LastToken = cancellation;
            var source = waiting.GetOrAdd(query, _ => new(TaskCreationOptions.RunContinuationsAsynchronously));
            Started.Enqueue(query);
            return source.Task;
        }

        public void Release(string query, params TaskHit[] hits) => waiting[query].SetResult(hits);
    }

    private static Task<IReadOnlyList<TaskHit>> Nothing(string query, CancellationToken cancellation) => Task.FromResult<IReadOnlyList<TaskHit>>([]);

    /// 条件成立之前让出主线程；不成立由 MainLoop 的时限报失败。
    private static async Task WaitUntil(Func<bool> condition)
    {
        while (!condition()) await Task.Delay(1);
    }

    [Fact]
    public void TypeTravelOpensWithTheFirstCharacter() => MainLoop.Run(async () =>
    {
        var main = Environment.CurrentManagedThreadId;
        var searched = 0;
        List<int> refreshed = [];
        var controller = new QuickFindController(En, (q, _) =>
        {
            searched = Environment.CurrentManagedThreadId;
            return Task.FromResult<IReadOnlyList<TaskHit>>([Todo("a", $"m{q}")]);
        });
        controller.ResultsChanged += () => refreshed.Add(Environment.CurrentManagedThreadId);
        Assert.False(controller.IsOpen);
        controller.Open(typing: "m");
        Assert.True(controller.IsOpen);
        Assert.Equal("m", controller.Model.Query);
        await controller.Settle();
        Assert.Equal([new QuickFindDestination.Todo("a")], controller.Model.Todos());
        Assert.NotEqual(main, searched); // 搜索不占主线程，结果回到主线程
        Assert.Equal([main], refreshed);
    });

    /// N34：每次输入都问一遍是不是日期；组字期间不问。
    [Fact]
    public void TheControllerAsksForATypedDate()
    {
        List<string> asked = [];
        var controller = new QuickFindController(En, Nothing, typedDay: text =>
        {
            asked.Add(text);
            return text == "1/1" ? new TypedDay.Page("2027-01-01", "Friday, Jan 1") : null;
        });
        controller.Open();
        controller.TextDidChange("1/", composing: true);
        Assert.Equal([""], asked);
        controller.TextDidChange("1/1", composing: false);
        Assert.Equal(new QuickFindDestination.Day("2027-01-01"), controller.Model.Confirm());
    }

    [Fact]
    public void CommandFOpensEmpty()
    {
        var controller = new QuickFindController(En, Nothing);
        controller.Open();
        Assert.Equal("", controller.Model.Query);
        Assert.Equal([QuickFindSectionKind.Lists, QuickFindSectionKind.QuickJump], controller.Model.Kinds());
    }

    [Fact]
    public void OldQueryReturningLastDoesNotOverwriteTheNewOne() => MainLoop.Run(async () =>
    {
        var gate = new GatedSearch();
        var controller = new QuickFindController(En, gate.Search);
        controller.Open();
        controller.TextDidChange("mi", composing: false);
        await WaitUntil(() => gate.Started.Count == 1);
        controller.TextDidChange("milk", composing: false);
        await WaitUntil(() => gate.Started.Count == 2);

        gate.Release("milk", Todo("n", "milk"));
        await WaitUntil(() => controller.Model.Todos().Any());
        gate.Release("mi", Todo("o", "mint"), Todo("n", "milk"));
        await controller.Settle();

        Assert.Equal("milk", controller.Model.Query);
        Assert.Equal([new QuickFindDestination.Todo("n")], controller.Model.Todos());
    });

    [Fact]
    public void CompositionDoesNotSearchAndReturnDoesNotJump() => MainLoop.Run(async () =>
    {
        var gate = new GatedSearch();
        List<QuickFindDestination> jumped = [];
        var controller = new QuickFindController(Zh, gate.Search, jumped.Add);
        controller.Open();
        controller.TextDidChange("mai", composing: true);
        Assert.False(controller.ReturnPressed(composing: true));
        await controller.Settle();
        Assert.Empty(gate.Started);
        Assert.Empty(jumped);
        Assert.True(controller.IsOpen);

        controller.TextDidChange("买", composing: false);
        await WaitUntil(() => gate.Started.Count == 1);
        gate.Release("买", Todo("a", "买猫粮"));
        await controller.Settle();
        Assert.True(controller.ReturnPressed(composing: false));
        Assert.Equal([new QuickFindDestination.Todo("a")], jumped);
        Assert.False(controller.IsOpen); // 跳转就关闭
    });

    [Fact]
    public void SearchErrorKeepsLocalSectionsAndContinueSearch() => MainLoop.Run(async () =>
    {
        var controller = new QuickFindController(En, (_, _) => throw new InvalidOperationException("boom"));
        controller.Open(typing: "inb");
        await controller.Settle();
        Assert.Equal([List(ListKind.Inbox), new QuickFindDestination.ContinueSearch("inb")], controller.Model.Items.Select(i => i.Destination));
        Assert.Null(controller.Model.PendingSearch);
    });

    /// 关掉面板：还没回来的搜索取消，晚到的结果不再刷新画面。Mac 上由任务取消保证。
    [Fact]
    public void ClosingCancelsTheSearchInFlight() => MainLoop.Run(async () =>
    {
        var gate = new GatedSearch();
        var refreshed = 0;
        var controller = new QuickFindController(En, gate.Search);
        controller.ResultsChanged += () => refreshed++;
        controller.Open(typing: "m");
        await WaitUntil(() => gate.Started.Count == 1);
        var late = controller.Settle();
        controller.Close();
        Assert.True(gate.LastToken.IsCancellationRequested);
        gate.Release("m", Todo("a", "milk"));
        await late;
        Assert.Equal(0, refreshed);
        Assert.Empty(controller.Model.Todos());
        // 再打开是新的一次。
        controller.Open(typing: "n");
        await WaitUntil(() => gate.Started.Count == 2);
        Assert.False(gate.LastToken.IsCancellationRequested);
        gate.Release("n", Todo("b", "nap"));
        await controller.Settle();
        Assert.Equal(1, refreshed);
    });

    /// M2：Ctrl+Enter 在新窗口跳过去；继续搜索和设置照旧在这个窗口。Mac 上由多窗口的测试覆盖。
    [Fact]
    public void ControlReturnOpensANewWindowExceptForSearchAndSettings()
    {
        List<QuickFindDestination> here = [], there = [];
        var controller = new QuickFindController(En, Nothing, here.Add, jumpInNewWindow: there.Add);
        void Return(string text, int down = 0)
        {
            controller.Open(text);
            controller.MoveSelection(down);
            Assert.True(controller.ReturnPressed(composing: false, inNewWindow: true));
        }
        Return("inb");
        Return("settings");
        Return("inb", down: 1);
        Assert.Equal([List(ListKind.Inbox)], there);
        Assert.Equal([Jump(QuickJump.Settings), new QuickFindDestination.ContinueSearch("inb")], here);
    }
}
