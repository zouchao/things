// 设置（⌘,，ui-design §5.10）。「常规」的移入日志，「快速添加」的全局快捷键录制（C2），
// 「集成」的允许外部添加（C2，design.md §9.1），「高级」的数据位置、备份与恢复；
// 其余分页（提醒、日历事件）随对应功能交付，这里先不放空页面。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookPlatform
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
    private let quickAdd: QuickAddCoordinator?
    let externalAddToggle = NSButton()
    private let hotKeyLabel = NSTextField(labelWithString: "")
    private let hotKeyStatus = NSTextField(wrappingLabelWithString: "")
    private var recorder: Any?
    private var tabs: NSTabViewController?

    /// 切到某一页（资源键作标识，例如首次录制快捷键时打开「快速添加」）。
    func select(tab key: String) {
        guard let tabs, let i = tabs.tabViewItems.firstIndex(where: { $0.identifier as? String == key }) else { return }
        tabs.selectedTabViewItemIndex = i
    }

    public init(store: CoreTaskStore, paths: AppPaths, localizer: Localizer, quickAdd: QuickAddCoordinator? = nil) {
        self.store = store
        self.paths = paths
        self.localizer = localizer
        self.quickAdd = quickAdd
        backups = BackupListModel(store: store, localizer: { localizer[$0] })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 440),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = localizer["command.app.settings"].replacingOccurrences(of: "…", with: "")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(item("settings.tab.general", "gearshape", generalPane()))
        if quickAdd != nil {
            tabs.addTabViewItem(item("settings.tab.quick_add", "keyboard", quickAddPane()))
        }
        tabs.addTabViewItem(item("settings.tab.integrations", "link", integrationsPane()))
        tabs.addTabViewItem(item("settings.tab.advanced", "externaldrive", advancedPane()))
        window.contentViewController = tabs
        self.tabs = tabs
        window.setContentSize(NSSize(width: 560, height: 440))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func item(_ key: String, _ symbol: String, _ view: NSView) -> NSTabViewItem {
        let vc = NSViewController()
        vc.view = view
        let item = NSTabViewItem(viewController: vc)
        item.label = localizer[key]
        item.identifier = key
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

    // MARK: 快速添加：全局快捷键（ui-design §7 规则 3）

    private func quickAddPane() -> NSView {
        let record = NSButton(title: localizer["settings.hotkey.record"], target: self, action: #selector(startRecording))
        let clear = NSButton(title: localizer["settings.hotkey.clear"], target: self, action: #selector(clearHotKey))
        let row = NSStackView(views: [NSTextField(labelWithString: localizer["settings.hotkey"]), hotKeyLabel, record, clear])
        hotKeyStatus.textColor = .secondaryLabelColor
        hotKeyStatus.stringValue = localizer["settings.hotkey.note"]
        refreshHotKey()
        return pane([row, hotKeyStatus])
    }

    private func refreshHotKey() {
        hotKeyLabel.stringValue = quickAdd?.binding.combo?.display ?? localizer["settings.hotkey.none"]
        hotKeyLabel.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
    }

    /// 下一次按键就是新的快捷键；Esc 取消。录制期间本窗口的按键不往下传。
    @objc private func startRecording() {
        hotKeyStatus.stringValue = localizer["settings.hotkey.recording"]
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.recorded(event) }
            return nil
        }
    }

    private func recorded(_ event: NSEvent) {
        if let recorder { NSEvent.removeMonitor(recorder) }
        recorder = nil
        guard event.keyCode != 53, let quickAdd else { // Esc
            hotKeyStatus.stringValue = localizer["settings.hotkey.note"]
            return
        }
        show(quickAdd.binding.record(HotKeyCombo(event: event)))
    }

    func show(_ outcome: HotKeyBinding.Outcome) {
        switch outcome {
        case .bound: hotKeyStatus.stringValue = localizer["settings.hotkey.note"]
        case .conflict(let combo, _): hotKeyStatus.stringValue = String(format: localizer["settings.hotkey.conflict"], combo.display)
        case .needsModifier: hotKeyStatus.stringValue = localizer["settings.hotkey.needs_modifier"]
        }
        refreshHotKey()
    }

    @objc private func clearHotKey() {
        quickAdd?.binding.clear()
        refreshHotKey()
    }

    // MARK: 集成：允许外部添加（design.md §9.1，默认关闭）

    private func integrationsPane() -> NSView {
        externalAddToggle.setButtonType(.switch)
        externalAddToggle.title = localizer["settings.external_add"]
        externalAddToggle.state = ((try? store.externalAddAllowed()) ?? false) ? .on : .off
        externalAddToggle.target = self
        externalAddToggle.action = #selector(externalAddChanged)
        let note = NSTextField(wrappingLabelWithString: localizer["settings.external_add.note"])
        note.textColor = .secondaryLabelColor
        let cli = NSTextField(labelWithString: localizer["settings.cli"])
        cli.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        cli.isSelectable = true
        return pane([externalAddToggle, note, cli])
    }

    @objc private func externalAddChanged() {
        do { try store.setExternalAddAllowed(externalAddToggle.state == .on) } catch { onError?(error) }
    }

    private func pane(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.frame = NSRect(x: 0, y: 0, width: 560, height: 380)
        for v in views where v is NSTextField {
            v.widthAnchor.constraint(lessThanOrEqualToConstant: 500).isActive = true
        }
        return stack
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
