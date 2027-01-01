// 列表控制器和画列表的控件之间的接缝：控制器改完模型，告诉控件该做什么。Mac 那边这些是 TaskListController 直接调 NSTableView。
namespace Errand.App.Lists;

/// 画列表的控件。行、选择、高度都从 `TaskListController.Model` 读，控件自己不留一份。
public interface ITaskListView
{
    /// 控件现在有几行。必须始终等于模型的行数：差一行，下一次点击、量高度就会越界。
    int RowCount { get; }

    /// 整个重画。滚动位置不动；正在编辑的卡片、分组标题还回原来的输入框、光标和选区，不能全选。
    void Reload();
    /// 只重画这几行，高度跟着变（展开、收起、分组标题变成放置目标）。
    void ReloadRows(IReadOnlyList<int> rows);
    /// 这一行的高度变了，单元格不重建（打字时光标留在原处）。
    void HeightChanged(int row);
    /// 删掉这几行（由大到小），其余的不重画。`animated`：淡出并收起。
    void RemoveRows(IReadOnlyList<int> rows, bool animated);
    /// 把选中的行换成 `TaskListController.SelectedRowIndexes`；期间的选择变化不是用户操作，不要再报回来。
    void ApplySelection();
    void ScrollToRow(int row);

    /// 键盘焦点回到列表。
    void FocusList();
    /// 焦点进打开着的卡片的标题。
    void FocusCardTitle(bool selectAll = false);
    /// 给读屏的播报。
    void Announce(string text);

    /// 卡片里正在用输入法组字：这时重画会打断输入，控制器推迟重查，等下一次 `CommitDraft`。
    bool IsComposing { get; }
    /// 备注按现在的宽度排出来多高（1…`TaskListModel.MaxNotesLines` 行）。
    double NotesHeight(string notes);
    /// 标签胶囊按现在的宽度排成几行；没有标签、也没在编辑标签时是 0。
    int TagLines(IReadOnlyList<string> titles);
}
