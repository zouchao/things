// 设置（⌘,，ui-design §5.10）。M1 有「常规」的移入日志和「高级」的数据位置、备份与恢复；
// 其余分页（提醒、日历事件、快速添加、集成）随对应功能交付，这里先不放空页面。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookStore

@MainActor
public final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: CoreTaskStore
    private let localizer: Localizer
    private let paths: AppPaths
    public let backups: BackupListModel
    private let table = NSTableView()
    private let logMode = NSPopUpButton()
    private let restoreButton = NSButton()
    private let status = NSTextField(labelWithString: "")
    /// 恢复前的确认框；测试替换成直接回答。
    public var confirm: (String) -> Bool = { text in
        let alert = NSAlert()
        alert.messageText = text
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localizer.system["settings.backup.restore"])
        alert.addButton(withTitle: Localizer.system["settings.cancel"])
        return alert.runModal() == .alertFirstButtonReturn
    }
    public var onError: ((Error) -> Void)?

    public init(store: CoreTaskStore, paths: AppPaths, localizer: Localizer) {
        self.store = store
        self.paths = paths
        self.localizer = localizer
        backups = BackupListModel(store: store, localizer: { localizer[$0] })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 440),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = localizer["command.app.settings"].replacingOccurrences(of: "…", with: "")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(item("settings.tab.general", "gearshape", generalPane()))
        tabs.addTabViewItem(item("settings.tab.advanced", "externaldrive", advancedPane()))
        window.contentViewController = tabs
        window.setContentSize(NSSize(width: 560, height: 440))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func item(_ key: String, _ symbol: String, _ view: NSView) -> NSTabViewItem {
        let vc = NSViewController()
        vc.view = view
        let item = NSTabViewItem(viewController: vc)
        item.label = localizer[key]
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    // MARK: 常规

    private func generalPane() -> NSView {
        let label = NSTextField(labelWithString: localizer["settings.log_mode"])
        for mode in LogMode.allCases {
            logMode.addItem(withTitle: localizer["settings.log_mode.\(mode.rawValue)"])
            logMode.lastItem?.representedObject = mode.rawValue
        }
        if let current = try? store.logMode(), let index = LogMode.allCases.firstIndex(of: current) {
            logMode.selectItem(at: index)
        }
        logMode.target = self
        logMode.action = #selector(logModeChanged)
        let note = NSTextField(wrappingLabelWithString: localizer["settings.log_mode.note"])
        note.textColor = .secondaryLabelColor
        let row = NSStackView(views: [label, logMode])
        let stack = NSStackView(views: [row, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.frame = NSRect(x: 0, y: 0, width: 560, height: 380)
        return stack
    }

    @objc private func logModeChanged() {
        guard let raw = logMode.selectedItem?.representedObject as? String, let mode = LogMode(rawValue: raw) else { return }
        do { try store.setLogMode(mode) } catch { onError?(error) }
    }

    // MARK: 高级

    private func advancedPane() -> NSView {
        let location = NSTextField(labelWithString: "\(localizer["settings.data_location"])  \(paths.directory.path)")
        location.lineBreakMode = .byTruncatingMiddle
        location.isSelectable = true
        let reveal = NSButton(title: localizer["settings.reveal"], target: self, action: #selector(revealData))
        let header = NSTextField(labelWithString: localizer["settings.backup.title"])
        header.font = .systemFont(ofSize: 13, weight: .semibold)

        let column = NSTableColumn(identifier: .init("snapshot"))
        column.title = localizer["settings.backup.title"]
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(localizer["settings.backup.title"])
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 200).isActive = true

        restoreButton.title = localizer["settings.backup.restore"]
        restoreButton.bezelStyle = .rounded
        restoreButton.target = self
        restoreButton.action = #selector(restoreSelected)
        restoreButton.isEnabled = false
        let now = NSButton(title: localizer["settings.backup.now"], target: self, action: #selector(backUpNow))
        status.textColor = .secondaryLabelColor
        let buttons = NSStackView(views: [now, restoreButton, status])

        let stack = NSStackView(views: [location, reveal, header, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
        stack.frame = NSRect(x: 0, y: 0, width: 560, height: 380)
        backups.reload()
        table.reloadData()
        return stack
    }

    public override func showWindow(_ sender: Any?) {
        backups.reload()
        table.reloadData()
        super.showWindow(sender)
    }

    @objc private func revealData() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.library])
    }

    @objc private func backUpNow() {
        do {
            try backups.backUpNow()
            table.reloadData()
            status.stringValue = localizer["settings.backup.done"]
        } catch {
            onError?(error)
        }
    }

    @objc private func restoreSelected() {
        let row = table.selectedRow
        guard backups.entries.indices.contains(row) else { return }
        do {
            try backups.restore(backups.entries[row], confirm: confirm)
            table.reloadData()
            status.stringValue = localizer["settings.backup.restored"]
        } catch {
            onError?(error)
        }
    }

    // MARK: 表格

    public func numberOfRows(in tableView: NSTableView) -> Int { backups.entries.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(labelWithString: backups.entries[row].title)
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        restoreButton.isEnabled = table.selectedRow >= 0
    }
}
