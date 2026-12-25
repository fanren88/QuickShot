import AppKit
import Carbon.HIToolbox
import ServiceManagement

@MainActor
final class SettingsController: NSObject, NSWindowDelegate, NSTabViewDelegate {
    static let shared = SettingsController()

    var onLanguageChanged: (() -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?
    var onApply: ((HotkeyStore.Action, HotkeyStore.Chord?) -> String?)?
    var onResetAll: (() -> Void)?

    private var panel: NSWindow?
    private var rows: [HotkeyStore.Action: NSButton] = [:]
    private var recordingAction: HotkeyStore.Action?
    private var monitor: Any?
    private var statusLabel: NSTextField?
    private lazy var launch = NSButton(checkboxWithTitle: "", target: self,
                                       action: #selector(toggleLaunch))
    private let launchHint = NSTextField(wrappingLabelWithString: "")

    func show() {
        if panel == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 308),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.delegate = self
            buildTabs(in: window)
            window.center()
            panel = window
        }
        refreshLaunch()
        refreshRows()
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    private func buildTabs(in window: NSWindow) {
        window.title = L10n.text("QuickShot 设置", "QuickShot Settings")
        let tabs = NSTabView(frame: NSRect(x: 16, y: 14, width: 438, height: 280))
        let pages = [
            (L10n.text("常规", "General"), generalPage()),
            (L10n.text("快捷键", "Shortcuts"), shortcutsPage()),
            (L10n.text("关于", "About"), aboutPage())
        ]
        for (name, page) in pages {
            let item = NSTabViewItem(identifier: name)
            item.label = name
            item.view = page
            tabs.addTabViewItem(item)
        }
        tabs.delegate = self
        window.contentView?.subviews = [tabs]
    }

    @objc private func changeLanguage(_ sender: NSPopUpButton) {
        guard let panel, let code = sender.selectedItem?.representedObject as? String,
              let language = AppLanguage(rawValue: code), language != AppLanguage.current else { return }
        AppLanguage.current = language
        buildTabs(in: panel)
        refreshLaunch()
        onLanguageChanged?()
    }

    private func pageWithHeader(_ subtitle: String) -> NSView {
        let page = NSView()
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.frame = NSRect(x: 22, y: 156, width: 60, height: 60)
        page.addSubview(icon)
        let name = NSTextField(labelWithString: "QuickShot")
        name.font = .systemFont(ofSize: 19, weight: .semibold)
        name.frame = NSRect(x: 94, y: 185, width: 280, height: 25)
        page.addSubview(name)
        let info = NSTextField(labelWithString: subtitle)
        info.textColor = .secondaryLabelColor
        info.frame = NSRect(x: 94, y: 162, width: 280, height: 18)
        page.addSubview(info)
        let separator = NSBox(frame: NSRect(x: 26, y: 137, width: 366, height: 1))
        separator.boxType = .separator
        page.addSubview(separator)
        return page
    }

    private func aboutPage() -> NSView {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
        let page = pageWithHeader(L10n.text("版本 \(version)", "Version \(version)"))
        let repository = "https://github.com/fanren88/QuickShot"
        let links = [(L10n.text("项目主页", "Project home"), repository), (L10n.text("问题反馈", "Feedback"), repository + "/issues")]
        for (index, link) in links.enumerated() {
            guard let url = URL(string: link.1) else { continue }
            let field = NSTextField(labelWithString: "")
            field.attributedStringValue = NSAttributedString(string: link.0 + " ↗", attributes: [
                .link: url, .font: NSFont.systemFont(ofSize: 13)
            ])
            field.isSelectable = true
            field.allowsEditingTextAttributes = true
            field.toolTip = url.absoluteString
            field.frame = NSRect(x: 26 + 146 * index, y: 84, width: 140, height: 22)
            page.addSubview(field)
        }
        let copyright = NSTextField(labelWithString: "© 2026 fanren88  ·  MIT License")
        copyright.font = .systemFont(ofSize: 12)
        copyright.textColor = .secondaryLabelColor
        copyright.frame = NSRect(x: 26, y: 28, width: 366, height: 18)
        page.addSubview(copyright)
        return page
    }

    private func generalPage() -> NSView {
        let page = NSView()
        let label = NSTextField(labelWithString: L10n.text("语言", "Language"))
        label.frame = NSRect(x: 26, y: 175, width: 100, height: 20)
        page.addSubview(label)
        let picker = NSPopUpButton(frame: NSRect(x: 140, y: 171, width: 252, height: 28), pullsDown: false)
        picker.setAccessibilityLabel(label.stringValue)
        for language in AppLanguage.allCases {
            picker.addItem(withTitle: language.name)
            picker.lastItem?.representedObject = language.rawValue
        }
        picker.selectItem(withTitle: AppLanguage.current.name)
        picker.target = self
        picker.action = #selector(changeLanguage(_:))
        page.addSubview(picker)
        let separator = NSBox(frame: NSRect(x: 26, y: 137, width: 366, height: 1))
        separator.boxType = .separator
        page.addSubview(separator)
        launch.title = L10n.text("开机自动启动", "Launch at login")
        launch.frame = NSRect(x: 24, y: 96, width: 360, height: 24)
        page.addSubview(launch)
        launchHint.font = .systemFont(ofSize: 12)
        launchHint.textColor = .secondaryLabelColor
        launchHint.frame = NSRect(x: 44, y: 56, width: 350, height: 36)
        page.addSubview(launchHint)
        let settings = NSButton(title: L10n.text("打开系统登录项…", "Open Login Items…"), target: self, action: #selector(openLoginItems))
        settings.frame = NSRect(x: 218, y: 16, width: 180, height: 32)
        page.addSubview(settings)
        return page
    }

    private func refreshLaunch() {
        let status = SMAppService.mainApp.status
        launch.state = status == .enabled ? .on : .off
        launchHint.stringValue = status == .requiresApproval
            ? L10n.text("请在系统设置的「登录项」中允许 QuickShot 自动启动。", "Allow QuickShot in System Settings under Login Items.")
            : L10n.text("开启后，登录 Mac 时 QuickShot 会自动出现在菜单栏。", "Show QuickShot in the menu bar when you log in.")
    }

    @objc private func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    @objc private func toggleLaunch() {
        let service = SMAppService.mainApp
        defer { refreshLaunch() }
        do {
            if launch.state == .off {
                try service.unregister()
            } else if service.status == .requiresApproval {
                openLoginItems()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = L10n.text("无法更改开机自动启动设置", "Couldn’t change the login setting")
            if let panel { alert.beginSheetModal(for: panel) }
        }
    }

    private func shortcutsPage() -> NSView {
        let page = NSView()
        let hint = NSTextField(labelWithString: L10n.text("点击键位后按下新组合。Esc 取消，Delete 清空。", "Click a shortcut to change it. Esc cancels, Delete clears."))
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 24, y: 198, width: 372, height: 20)
        page.addSubview(hint)
        for (index, action) in HotkeyStore.Action.allCases.enumerated() {
            let y = 154 - index * 44
            let label = NSTextField(labelWithString: action.label)
            label.frame = NSRect(x: 24, y: y + 6, width: 180, height: 20)
            page.addSubview(label)
            let button = NSButton(title: HotkeyStore.displayString(for: action),
                                  target: self, action: #selector(record(_:)))
            button.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
            button.frame = NSRect(x: 224, y: y, width: 174, height: 32)
            button.identifier = NSUserInterfaceItemIdentifier(action.rawValue)
            button.setAccessibilityLabel(action.label + L10n.text("快捷键", " shortcut"))
            page.addSubview(button)
            rows[action] = button
        }
        let status = NSTextField(wrappingLabelWithString: "")
        status.font = .systemFont(ofSize: 11)
        status.textColor = .systemRed
        status.frame = NSRect(x: 24, y: 10, width: 226, height: 38)
        page.addSubview(status)
        statusLabel = status
        let reset = NSButton(title: L10n.text("恢复默认", "Restore Defaults"), target: self, action: #selector(resetAll))
        reset.frame = NSRect(x: 258, y: 16, width: 140, height: 32)
        page.addSubview(reset)
        return page
    }

    func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        finishRecording()
        statusLabel?.stringValue = ""
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshLaunch() }
    func windowDidResignKey(_ notification: Notification) { finishRecording() }
    func windowWillClose(_ notification: Notification) { finishRecording() }

    // MARK: - 录制

    @objc private func record(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let action = HotkeyStore.Action(rawValue: raw) else { return }
        if recordingAction == nil { onRecordingChanged?(true) }
        recordingAction = action
        statusLabel?.stringValue = ""
        refreshRows()
        sender.title = L10n.text("按下新键…", "Press shortcut…")
        installMonitor()
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, let action = self.recordingAction else { return event }
            self.handleRecordedEvent(event, for: action)
            return nil
        }
    }

    private func handleRecordedEvent(_ event: NSEvent, for action: HotkeyStore.Action) {
        if event.keyCode == UInt16(kVK_Escape) {
            finishRecording()
            return
        }

        // Snipaste：Backspace / Delete 清空当前热键
        if event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete) {
            apply(nil, to: action)
            return
        }

        let chord = HotkeyStore.Chord(keyCode: Int(event.keyCode),
                                      modifiers: HotkeyStore.carbonModifiers(from: event.modifierFlags))

        guard HotkeyStore.isAllowed(chord) else {
            finishRecording()
            flash(L10n.text("请使用 ⌘ / ⌥ / ⌃ 组合键，或单独的 F1–F12", "Use ⌘, ⌥ or ⌃ with a key, or F1–F12 alone."))
            NSSound.beep()
            return
        }

        if let other = HotkeyStore.conflictingAction(for: chord, excluding: action) {
            finishRecording()
            flash(L10n.text("与「\(other.label)」冲突", "Already used for \(other.label)"))
            NSSound.beep()
            return
        }

        apply(chord, to: action)
    }

    private func apply(_ chord: HotkeyStore.Chord?, to action: HotkeyStore.Action) {
        let error = onApply?(action, chord)
        finishRecording()
        if let message = error {
            refreshRows()
            flash(message)
            NSSound.beep()
            return
        }
        refreshRows()
        statusLabel?.stringValue = ""
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func finishRecording() {
        guard recordingAction != nil else { return }
        recordingAction = nil
        removeMonitor()
        onRecordingChanged?(false)
        refreshRows()
    }

    private func refreshRows() {
        for (action, button) in rows {
            if recordingAction == action {
                button.title = L10n.text("按下新键…", "Press shortcut…")
            } else {
                button.title = HotkeyStore.displayString(for: action)
            }
        }
    }

    // MARK: - 恢复默认

    @objc private func resetAll() {
        finishRecording()
        onResetAll?()
        refreshRows()
        statusLabel?.stringValue = ""
    }

    private func flash(_ message: String) {
        statusLabel?.stringValue = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            if self?.statusLabel?.stringValue == message {
                self?.statusLabel?.stringValue = ""
            }
        }
    }
}
