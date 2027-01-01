namespace Errand.App.Lists;

/// 过一会儿在原来的线程上做一件事；`Dispose` 就是不做了。
internal sealed class DelayedCall : IDisposable
{
    private readonly CancellationTokenSource cancel = new();

    public DelayedCall(TimeSpan delay, Action action) => Wait(delay, action);

    private async void Wait(TimeSpan delay, Action action)
    {
        try
        {
            await Task.Delay(delay, cancel.Token);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        // 到了时间、还没轮到执行时也可能被取消。
        if (!cancel.IsCancellationRequested) action();
    }

    public void Dispose() => cancel.Cancel();
}
