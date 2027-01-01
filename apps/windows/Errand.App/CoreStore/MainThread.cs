namespace Errand.App.CoreStore;

/// 主线程：数据源只在它上面通知订阅者（Swift 的 @MainActor）。
public interface IMainThread
{
    bool IsCurrent { get; }
    /// 排到主线程的队列里，按顺序执行。
    void Post(Action action);
}

/// 当前线程和它的 SynchronizationContext。WinUI 的界面线程自带一个（DispatcherQueueSynchronizationContext），
/// 所以在界面线程上打开库就够了，不用另外接线。
public sealed class MainThread : IMainThread
{
    private readonly int thread = Environment.CurrentManagedThreadId;
    private readonly SynchronizationContext context;

    private MainThread(SynchronizationContext context) => this.context = context;

    public static MainThread Capture() =>
        new(SynchronizationContext.Current ?? throw new InvalidOperationException("open the store on the UI thread"));

    public bool IsCurrent => Environment.CurrentManagedThreadId == thread;
    public void Post(Action action) => context.Post(_ => action(), null);
}
