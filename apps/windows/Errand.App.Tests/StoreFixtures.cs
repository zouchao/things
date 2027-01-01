using System.Collections.Concurrent;
using System.Globalization;
using System.Runtime.InteropServices;
using Errand.App.CoreStore;
using Errand.App.Store;

namespace Errand.App.Tests;

/// 不带参数的列表，写断言用。
internal static class V
{
    public static readonly ViewID Inbox = new ViewID.Inbox(), Today = new ViewID.Today(), Upcoming = new ViewID.Upcoming(),
        Anytime = new ViewID.Anytime(), Someday = new ViewID.Someday(), Logbook = new ViewID.Logbook(), Trash = new ViewID.Trash(),
        Repeating = new ViewID.Repeating(), Deadlines = new ViewID.Deadlines(), AllProjects = new ViewID.AllProjects(),
        LoggedProjects = new ViewID.LoggedProjects(), Tomorrow = new ViewID.Tomorrow(), Notes = new ViewID.Notes(),
        Jira = new ViewID.Jira(), Teams = new ViewID.Teams(), Calendar = new ViewID.Calendar();

    public static ViewID Project(string id) => new ViewID.Project(id);
    public static ViewID Area(string id) => new ViewID.Area(id);
    public static ViewID Heading(string id) => new ViewID.Heading(id);
    public static ViewID Day(LocalDay date) => new ViewID.Day(date);
}

internal static class StoreTesting
{
    public static readonly TaskSectionKind Plain = new TaskSectionKind.Plain();

    public static CoreTaskStore InMemory(LocalDay today) => CoreTaskStore.InMemory(today, new TestMainThread());
    public static RecordingTaskStore Recording(LocalDay today) => RecordingTaskStore.InMemory(today, new TestMainThread());

    public static string Create(this ITaskStore store, string title, ViewID view, string? after = null) => store.Create(title, "", view, after);
    public static IEnumerable<string> Ids(this ITaskStore store, ViewID view) => store.Query(view).Rows.Select(r => r.Id);
    public static IEnumerable<string> Titles(this ITaskStore store, ViewID view) => store.Query(view).Rows.Select(r => r.Title);
    public static IEnumerable<TaskSectionKind> Kinds(this ITaskStore store, ViewID view) => store.Query(view).Sections.Select(s => s.Kind);
    public static IEnumerable<string[]> TitlesBySection(this ITaskStore store, ViewID view) =>
        store.Query(view).Sections.Select(s => s.Rows.Select(r => r.Title).ToArray());
    public static When On(LocalDay day, bool evening = false) => new When.On(day, evening);

    /// 记下之后的每次通知。
    public static List<StoreChange> Changes(this ITaskStore store)
    {
        List<StoreChange> changes = [];
        store.Subscribe(changes.Add);
        return changes;
    }

    public static void AssertFails(string code, Action action) => Assert.Equal(code, Assert.Throws<StoreError>(action).Code);

    public static void AssertSet<T>(IEnumerable<T> expected, IEnumerable<T> actual) => Assert.Equal(expected.ToHashSet(), actual.ToHashSet());
}

/// 测试里的主线程：创建它的线程；别的线程投递来的排着队，由测试取出来执行。
internal sealed class TestMainThread : IMainThread
{
    private readonly int thread = Environment.CurrentManagedThreadId;
    private readonly BlockingCollection<Action> posted = [];

    public bool IsCurrent => Environment.CurrentManagedThreadId == thread;
    public int PostedCount => posted.Count;
    public void Post(Action action) => posted.Add(action);

    /// 执行下一个投递来的；等 5 秒还没有就失败。
    public void RunNext()
    {
        Assert.True(IsCurrent);
        Assert.True(posted.TryTake(out var action, TimeSpan.FromSeconds(5)), "nothing was posted to the main thread");
        action();
    }
}

/// 带消息循环的主线程，和界面线程一样：`await` 之后回到这里。10 秒没跑完就失败。
internal sealed class MainLoop : SynchronizationContext
{
    private readonly BlockingCollection<Action> queue = [];

    public override void Post(SendOrPostCallback callback, object? state) => queue.Add(() => callback(state));

    public static void Run(Func<Task> body)
    {
        var previous = Current;
        var loop = new MainLoop();
        SetSynchronizationContext(loop);
        try
        {
            var task = body();
            task.ContinueWith(_ => loop.queue.Add(() => { }), TaskScheduler.Default);
            while (!task.IsCompleted)
            {
                Assert.True(loop.queue.TryTake(out var action, TimeSpan.FromSeconds(10)), "the test hung");
                action();
            }
            task.GetAwaiter().GetResult();
        }
        finally
        {
            SetSynchronizationContext(previous);
        }
    }
}

/// 一个临时目录里的磁盘库，用完删掉。
internal sealed class TempLibrary : IDisposable
{
    /// 名字短：里面还要放 socket，路径长度有上限。
    public string Directory { get; } = System.IO.Directory.CreateTempSubdirectory("errand-").FullName;
    public string Library => Path.Combine(Directory, "errand.sqlite");

    public CoreTaskStore Open(LocalDay today) => CoreTaskStore.Open(Library, today, new TestMainThread());
    public void Dispose() => System.IO.Directory.Delete(Directory, recursive: true);
}

/// 固定当前线程的区域格式（日期的日月先后跟着它），用完还原。`CurrentCulture` 各线程各有一份，并行的测试互不影响。
/// 取区域出厂的格式：在 Windows 上，`name` 恰好是本机区域时 `new CultureInfo(name)` 会带上用户自定义的短日期，测试就跟着机器变了。
internal sealed class CultureScope : IDisposable
{
    private readonly CultureInfo previous = CultureInfo.CurrentCulture;

    /// <param name="shortDate">用户在系统里自定义的短日期格式；不传是这个区域原来的。</param>
    public CultureScope(string name, string? shortDate = null)
    {
        var culture = new CultureInfo(name, useUserOverride: false);
        if (shortDate is not null) culture.DateTimeFormat.ShortDatePattern = shortDate;
        CultureInfo.CurrentCulture = culture;
    }

    public void Dispose() => CultureInfo.CurrentCulture = previous;
}

/// 只在 Mac 和 Linux 上跑；Windows 上算跳过，不算通过。
internal sealed class UnixFactAttribute : FactAttribute
{
    public UnixFactAttribute()
    {
        if (OperatingSystem.IsWindows()) Skip = "Unix socket client";
    }
}

/// 系统自带的 SQLite，只用来造一个旧格式的库。Windows 的是 winsqlite3.dll。
internal static class SystemSqlite
{
    static SystemSqlite() => NativeLibrary.SetDllImportResolver(typeof(SystemSqlite).Assembly, (name, _, _) =>
        name != "sqlite3" ? IntPtr.Zero : NativeLibrary.Load(
            OperatingSystem.IsWindows() ? "winsqlite3.dll" : OperatingSystem.IsMacOS() ? "/usr/lib/libsqlite3.dylib" : "libsqlite3.so.0"));

    public static void Execute(string path, string sql)
    {
        Assert.Equal(0, sqlite3_open(path, out var db));
        try
        {
            Assert.Equal(0, sqlite3_exec(db, sql, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero));
        }
        finally
        {
            sqlite3_close(db);
        }
    }

    [DllImport("sqlite3")]
    private static extern int sqlite3_open([MarshalAs(UnmanagedType.LPUTF8Str)] string path, out IntPtr db);
    [DllImport("sqlite3")]
    private static extern int sqlite3_exec(IntPtr db, [MarshalAs(UnmanagedType.LPUTF8Str)] string sql, IntPtr callback, IntPtr context, IntPtr error);
    [DllImport("sqlite3")]
    private static extern int sqlite3_close(IntPtr db);
}
