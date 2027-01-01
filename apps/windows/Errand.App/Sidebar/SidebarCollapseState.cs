// 移植自 apps/macos/Sources/ErrandSidebar/SidebarModel.swift 的 SidebarCollapseState。
namespace Errand.App.Sidebar;

/// 本机偏好里的字符串列表（Mac 上是 UserDefaults）。没存过的键是空的。Windows 的实现由外壳（A2w）给。
public interface IStringListPreferences
{
    IReadOnlyList<string> Get(string key);
    void Set(string key, IReadOnlyList<string> values);
}

/// 只在内存里：测试和预览用。
public sealed class InMemoryStringListPreferences : IStringListPreferences
{
    private readonly Dictionary<string, IReadOnlyList<string>> values = [];

    public IReadOnlyList<string> Get(string key) => values.GetValueOrDefault(key, []);
    public void Set(string key, IReadOnlyList<string> list) => values[key] = [.. list];
}

/// 领域折叠状态，存在本机偏好里（T02："折叠状态持久化"）。
public sealed class SidebarCollapseState(IStringListPreferences preferences)
{
    private const string Key = "errand.sidebar.collapsedAreas";

    public bool IsCollapsed(string area) => preferences.Get(Key).Contains(area);

    public void Set(string area, bool collapsed)
    {
        var areas = preferences.Get(Key).Where(a => a != area);
        if (collapsed) areas = areas.Append(area);
        preferences.Set(Key, [.. areas.Order(StringComparer.Ordinal)]);
    }
}
