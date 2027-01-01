// 本机偏好的存取接口，对应 Mac 代码里直接用的 UserDefaults。Windows 的实现留给 A2w（见 W1C-REPORT.md）。
using System.Security.Cryptography;
using System.Text;

namespace Errand.App.Platform;

/// 本机的偏好，不随库同步。没存过的键是 null。
public interface IPreferenceStore
{
    bool? GetBool(string key);
    string? GetString(string key);
    void Set(string key, bool value);
    void Set(string key, string value);
}

/// 测试和预览用：只在内存里。
public sealed class InMemoryPreferenceStore : IPreferenceStore
{
    private readonly Dictionary<string, object> values = [];

    public IReadOnlyDictionary<string, object> Values => values;

    public bool? GetBool(string key) => values.GetValueOrDefault(key) as bool?;
    public string? GetString(string key) => values.GetValueOrDefault(key) as string;
    public void Set(string key, bool value) => values[key] = value;
    public void Set(string key, string value) => values[key] = value;
}

/// 试用库（ERRAND_DATA_DIR）的偏好键前缀：按库路径算，正式库没有前缀。试用库不能读写正式库的设置。
internal static class LibraryPrefix
{
    public static string For(string? library)
    {
        if (library is null) return "";
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(Resolve(library, depth: 40)));
        return $"lib-{Convert.ToHexStringLower(digest.AsSpan(0, 12))}/";
    }

    /// 绝对路径，去掉末尾的斜杠，逐级换成符号链接指向的位置：同一个库换个写法还是同一份偏好。
    /// 循环链接之类解不开的，到 depth 为止，按字面路径算。
    private static string Resolve(string library, int depth)
    {
        var path = Path.GetFullPath(library);
        var resolved = Path.GetPathRoot(path)!;
        foreach (var part in path[resolved.Length..].Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries))
        {
            resolved = Path.Combine(resolved, part);
            var info = new DirectoryInfo(resolved);
            try
            {
                if (depth > 0 && info.LinkTarget is not null && info.ResolveLinkTarget(returnFinalTarget: true) is { } target)
                    resolved = Resolve(target.FullName, depth - 1);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
            }
        }
        return resolved;
    }
}
