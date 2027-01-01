// 诊断日志：数据目录里的 errand.log，满 `limit` 字节换成 errand.log.1（只留一份旧的）。
// 移植自 apps/macos/Sources/ErrandPlatform/DiagnosticLog.swift。只记数量、时刻和标识符，不写任务标题和备注，不写 token。
using System.Globalization;
using System.Text;

namespace Errand.App.Platform;

public sealed class DiagnosticLog(string directory, int limit = 512 * 1024, Func<DateTimeOffset>? clock = null)
{
    public const string FileName = "errand.log";

    private readonly string path = Path.Combine(directory, FileName);
    private readonly Func<DateTimeOffset> clock = clock ?? (() => DateTimeOffset.Now);

    /// 写一行。写不进去（只读目录等）就算了：日志不能影响应用。
    public void Write(string message)
    {
        var time = clock().ToLocalTime().ToString("yyyy-MM-dd'T'HH:mm:sszzz", CultureInfo.InvariantCulture);
        var line = $"{time} [{Environment.ProcessId}] {message.ReplaceLineEndings(" ")}\n";
        Attempt(RotateIfFull);
        Attempt(() =>
        {
            var options = new FileStreamOptions { Mode = FileMode.Append, Access = FileAccess.Write, Share = FileShare.ReadWrite | FileShare.Delete };
            // 只有本用户能读。Windows 上靠数据目录（%LocalAppData%）自己的权限。
            if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            using var file = new FileStream(path, options);
            file.Write(Encoding.UTF8.GetBytes(line));
        });
    }

    private void RotateIfFull()
    {
        var file = new FileInfo(path);
        if (file.Exists && file.Length >= limit) File.Move(path, path + ".1", overwrite: true);
    }

    private static void Attempt(Action action)
    {
        try
        {
            action();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
        }
    }
}
