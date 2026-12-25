import AppKit

/// 状态栏图标（程序化绘制，模板样式）
enum StatusIcon {
    static func make() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.labelColor.setStroke()

        // 相机机身
        let body = NSBezierPath(roundedRect: NSRect(x: 1.5, y: 5, width: 15, height: 11), xRadius: 2.5, yRadius: 2.5)
        body.lineWidth = 1.4
        body.stroke()

        // 取景框突起
        let bump = NSBezierPath()
        bump.move(to: NSPoint(x: 6.5, y: 16))
        bump.line(to: NSPoint(x: 7.5, y: 17.5))
        bump.line(to: NSPoint(x: 10.5, y: 17.5))
        bump.line(to: NSPoint(x: 11.5, y: 16))
        bump.lineWidth = 1.2
        bump.stroke()

        // 镜头圆点
        let lens = NSBezierPath(ovalIn: NSRect(x: 7, y: 7.5, width: 4, height: 4))
        NSColor.labelColor.setFill()
        lens.fill()

        image.unlockFocus()
        image.isTemplate = true
        return image
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let hotkeys = HotkeyCenter.shared

    private lazy var selection = SelectionController()

    private var shotMenuItem: NSMenuItem?
    private var recordMenuItem: NSMenuItem?
    private var longCaptureMenuItem: NSMenuItem?
    /// 录入快捷键期间暂停全局热键，避免录制时误触发
    private var hotkeysSuspended = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupSettings()
        registerHotkeys()
        CaptureEngine.warmUp()
        selection.onRegionPicked = { [weak self] mode, rect, screen in
            self?.handleRegionPicked(mode: mode, rect: rect, screen: screen)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        PasteboardService.finishPendingCopy()
    }

    // MARK: - 状态栏

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = StatusIcon.make()
        statusItem = item
        refreshStatusMenu()
    }

    private func refreshStatusMenu() {
        let menu = buildMenu()
        menu.delegate = self
        statusItem?.menu = menu
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        let shot = NSMenuItem(title: L10n.text("截图", "Screenshot"), action: #selector(startScreenshot), keyEquivalent: "")
        shot.target = self
        menu.addItem(shot)
        shotMenuItem = shot

        let record = NSMenuItem(title: L10n.text("录屏", "Screen Recording"), action: #selector(toggleRecording), keyEquivalent: "")
        record.target = self
        menu.addItem(record)
        recordMenuItem = record

        let longCapture = NSMenuItem(title: L10n.text("滚动长截图", "Scrolling Capture"), action: #selector(toggleLongCapture), keyEquivalent: "")
        longCapture.target = self
        menu.addItem(longCapture)
        longCaptureMenuItem = longCapture

        menu.addItem(.separator())

        let settings = NSMenuItem(title: L10n.text("设置…", "Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let closePins = NSMenuItem(title: L10n.text("关闭所有贴图", "Close All Pins"), action: #selector(closeAllPins), keyEquivalent: "")
        closePins.target = self
        menu.addItem(closePins)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: L10n.text("退出 QuickShot", "Quit QuickShot"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        return menu
    }

    // MARK: - 快捷键

    private func setupSettings() {
        let settings = SettingsController.shared
        settings.onLanguageChanged = { [weak self] in self?.refreshStatusMenu() }
        settings.onRecordingChanged = { [weak self] recording in
            guard let self else { return }
            self.hotkeysSuspended = recording
            if recording {
                self.hotkeys.unregisterAll()
            } else {
                self.registerHotkeys()
            }
        }
        settings.onApply = { [weak self] action, chord in
            guard let self else { return L10n.text("应用已退出", "QuickShot has quit.") }
            return self.applyHotkey(chord, to: action)
        }
        settings.onResetAll = { [weak self] in
            HotkeyStore.resetAll()
            self?.registerHotkeys()
        }
    }

    @objc private func openSettings() {
        SettingsController.shared.show()
    }

    /// 按当前存储重新注册全部全局热键。录入快捷键时保持暂停。
    private func registerHotkeys() {
        hotkeys.unregisterAll()
        guard !hotkeysSuspended else { return }

        register(.screenshot) { [weak self] in self?.startScreenshot() }
        register(.recording) { [weak self] in self?.toggleRecording() }
        register(.longCapture) { [weak self] in self?.toggleLongCapture() }
    }

    private func register(_ action: HotkeyStore.Action, handler: @escaping () -> Void) {
        guard let chord = HotkeyStore.currentChord(for: action) else { return }
        _ = hotkeys.register(keyCode: chord.keyCode,
                             modifiers: chord.modifiers,
                             action: action.rawValue,
                             handler: handler)
    }

    /// 写入新键位并探测能否注册。失败时回滚到原来的键。
    private func applyHotkey(_ chord: HotkeyStore.Chord?, to action: HotkeyStore.Action) -> String? {
        let previous = HotkeyStore.currentChord(for: action)
        HotkeyStore.setChord(chord, for: action)

        if let chord {
            let ok = hotkeys.register(keyCode: chord.keyCode,
                                      modifiers: chord.modifiers,
                                      action: action.rawValue,
                                      handler: handler(for: action))
            // 录入快捷键期间全局热键保持暂停
            if hotkeysSuspended {
                hotkeys.unregister(action: action.rawValue)
            }
            if !ok {
                HotkeyStore.setChord(previous, for: action)
                if !hotkeysSuspended {
                    registerHotkeys()
                }
                return L10n.text("无法注册该快捷键，可能已被占用", "This shortcut may already be in use.")
            }
        } else if !hotkeysSuspended {
            hotkeys.unregister(action: action.rawValue)
        }
        return nil
    }

    private func handler(for action: HotkeyStore.Action) -> () -> Void {
        switch action {
        case .screenshot: return { [weak self] in self?.startScreenshot() }
        case .recording: return { [weak self] in self?.toggleRecording() }
        case .longCapture: return { [weak self] in self?.toggleLongCapture() }
        }
    }

    // MARK: - 动作

    @objc private func startScreenshot() {
        Task { @MainActor in
            await selection.begin(mode: .screenshot)
        }
    }

    @objc private func toggleRecording() {
        if #available(macOS 15.0, *) {
            if RecordingController.shared.isRecording {
                RecordingController.shared.stop()
            } else {
                Task { @MainActor in
                    await selection.begin(mode: .recording)
                }
            }
        } else {
            presentVersionAlert(feature: L10n.text("录屏", "Screen Recording"), version: "15.0")
        }
    }

    @objc private func toggleLongCapture() {
        if #available(macOS 14.0, *) {
            if LongCaptureController.shared.isActive {
                LongCaptureController.shared.finish()
            } else {
                Task { @MainActor in
                    await selection.begin(mode: .scroll)
                }
            }
        } else {
            presentVersionAlert(feature: L10n.text("滚动长截图", "Scrolling Capture"), version: "14.0")
        }
    }

    @objc private func closeAllPins() {
        PinManager.shared.closeAll()
    }

    // MARK: - 选区回调（录屏 / 滚动长截图）

    private func handleRegionPicked(mode: SelectionController.Mode, rect: CGRect, screen: NSScreen) {
        switch mode {
        case .recording:
            if #available(macOS 15.0, *) {
                RecordingController.shared.prepare(region: rect, screen: screen)
            } else {
                presentVersionAlert(feature: L10n.text("录屏", "Screen Recording"), version: "15.0")
            }
        case .scroll:
            if #available(macOS 14.0, *) {
                LongCaptureController.shared.start(region: rect, screen: screen)
            } else {
                presentVersionAlert(feature: L10n.text("滚动长截图", "Scrolling Capture"), version: "14.0")
            }
        default:
            break
        }
    }

    // MARK: - 提示

    private func presentVersionAlert(feature: String, version: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L10n.text("\(feature)需要更高版本的 macOS", "\(feature) requires a newer macOS version")
        alert.informativeText = L10n.text("此功能需要 macOS \(version) 或更高版本，当前系统不支持。", "This feature requires macOS \(version) or later.")
        alert.runModal()
    }
}

// MARK: - 菜单动态刷新（录制/拼接状态）

extension AppDelegate: NSMenuDelegate {

    func menuNeedsUpdate(_ menu: NSMenu) {
        shotMenuItem?.title = menuTitle(L10n.text("截图", "Screenshot"), action: .screenshot)
        if #available(macOS 15.0, *) {
            let recordTitle = RecordingController.shared.isRecording ? L10n.text("停止录屏", "Stop Recording") : L10n.text("录屏（区域）", "Record Area")
            recordMenuItem?.title = menuTitle(recordTitle, action: .recording)
        } else {
            recordMenuItem?.title = L10n.text("录屏（需 macOS 15）", "Record Area (requires macOS 15)")
        }
        if #available(macOS 14.0, *) {
            let longTitle = LongCaptureController.shared.isActive ? L10n.text("完成滚动截图", "Finish Scrolling Capture") : L10n.text("滚动长截图", "Scrolling Capture")
            longCaptureMenuItem?.title = menuTitle(longTitle, action: .longCapture)
        } else {
            longCaptureMenuItem?.title = L10n.text("滚动长截图（需 macOS 14）", "Scrolling Capture (requires macOS 14)")
        }
    }

    private func menuTitle(_ title: String, action: HotkeyStore.Action) -> String {
        guard let chord = HotkeyStore.currentChord(for: action) else { return title }
        return "\(title)    \(HotkeyStore.displayString(chord))"
    }
}
