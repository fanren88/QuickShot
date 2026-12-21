import AppKit
import Carbon.HIToolbox
import ServiceManagement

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

/// 常量：快捷键、默认值
enum Constants {
    static let bundleIdentifier = "com.azure.quickshot"
    /// 截图
    static let hotkeyScreenshot = (keyCode: kVK_ANSI_S, modifiers: UInt32(optionKey | shiftKey))
    /// 截图 OCR
    static let hotkeyOCR = (keyCode: kVK_ANSI_O, modifiers: UInt32(optionKey | shiftKey))
    /// 取色
    static let hotkeyColor = (keyCode: kVK_ANSI_C, modifiers: UInt32(optionKey | shiftKey))
    /// 录屏
    static let hotkeyRecord = (keyCode: kVK_ANSI_W, modifiers: UInt32(optionKey | shiftKey))
    /// 滚动长截图
    static let hotkeyLongCapture = (keyCode: kVK_ANSI_L, modifiers: UInt32(optionKey | shiftKey))
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let hotkeys = HotkeyCenter.shared

    private lazy var selection = SelectionController()
    private let pinManager = PinManager()
    private let colorPicker = ColorPickerService()
    private var ocrPanelController: OCRPanelController?

    private var recordMenuItem: NSMenuItem?
    private var longCaptureMenuItem: NSMenuItem?
    private var autoLaunchMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        registerHotkeys()
        CaptureEngine.warmUp()
        selection.onRegionPicked = { [weak self] mode, rect, screen in
            self?.handleRegionPicked(mode: mode, rect: rect, screen: screen)
        }
    }

    // MARK: - 状态栏

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = StatusIcon.make()
        let menu = buildMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        let shot = NSMenuItem(title: "截图", action: #selector(startScreenshot), keyEquivalent: "")
        shot.target = self
        menu.addItem(shot)

        let delay = NSMenuItem(title: "延时截图", action: nil, keyEquivalent: "")
        let delayMenu = NSMenu()
        for (label, seconds) in [("1 秒", 1), ("3 秒", 3), ("5 秒", 5)] {
            let item = NSMenuItem(title: label, action: #selector(startDelayedScreenshot(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = seconds
            delayMenu.addItem(item)
        }
        menu.setSubmenu(delayMenu, for: delay)
        menu.addItem(delay)

        let ocr = NSMenuItem(title: "截图 OCR", action: #selector(startOCRCapture), keyEquivalent: "")
        ocr.target = self
        menu.addItem(ocr)

        let record = NSMenuItem(title: "录屏", action: #selector(toggleRecording), keyEquivalent: "")
        record.target = self
        menu.addItem(record)
        recordMenuItem = record

        let longCapture = NSMenuItem(title: "滚动长截图", action: #selector(toggleLongCapture), keyEquivalent: "")
        longCapture.target = self
        menu.addItem(longCapture)
        longCaptureMenuItem = longCapture

        menu.addItem(.separator())

        let autoLaunch = NSMenuItem(title: "开机自动启动", action: #selector(toggleAutoLaunch), keyEquivalent: "")
        autoLaunch.target = self
        menu.addItem(autoLaunch)
        autoLaunchMenuItem = autoLaunch

        let color = NSMenuItem(title: "取色", action: #selector(pickColor), keyEquivalent: "")
        color.target = self
        menu.addItem(color)

        let closePins = NSMenuItem(title: "关闭所有贴图", action: #selector(closeAllPins), keyEquivalent: "")
        closePins.target = self
        menu.addItem(closePins)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 QuickShot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        return menu
    }

    // MARK: - 快捷键

    private func registerHotkeys() {
        hotkeys.register(keyCode: Constants.hotkeyScreenshot.keyCode,
                         modifiers: Constants.hotkeyScreenshot.modifiers) { [weak self] in
            self?.startScreenshot()
        }
        hotkeys.register(keyCode: Constants.hotkeyOCR.keyCode,
                         modifiers: Constants.hotkeyOCR.modifiers) { [weak self] in
            self?.startOCRCapture()
        }
        hotkeys.register(keyCode: Constants.hotkeyColor.keyCode,
                         modifiers: Constants.hotkeyColor.modifiers) { [weak self] in
            self?.pickColor()
        }
        hotkeys.register(keyCode: Constants.hotkeyRecord.keyCode,
                         modifiers: Constants.hotkeyRecord.modifiers) { [weak self] in
            self?.toggleRecording()
        }
        hotkeys.register(keyCode: Constants.hotkeyLongCapture.keyCode,
                         modifiers: Constants.hotkeyLongCapture.modifiers) { [weak self] in
            self?.toggleLongCapture()
        }
    }

    // MARK: - 动作

    @objc private func startScreenshot() {
        Task { @MainActor in
            await selection.begin(mode: .screenshot)
        }
    }

    @objc private func startDelayedScreenshot(_ sender: NSMenuItem) {
        let seconds = sender.representedObject as? Int ?? 1
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            await selection.begin(mode: .screenshot)
        }
    }

    @objc private func startOCRCapture() {
        Task { @MainActor in
            await selection.begin(mode: .ocr)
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
            presentVersionAlert(feature: "录屏", version: "15.0")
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
            presentVersionAlert(feature: "滚动长截图", version: "14.0")
        }
    }

    @objc private func toggleAutoLaunch() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "设置开机自启动失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func pickColor() {
        colorPicker.begin()
    }

    @objc private func closeAllPins() {
        pinManager.closeAll()
    }

    // MARK: - 选区回调（录屏 / 滚动长截图）

    private func handleRegionPicked(mode: SelectionController.Mode, rect: CGRect, screen: NSScreen) {
        switch mode {
        case .recording:
            if #available(macOS 15.0, *) {
                RecordingController.shared.prepare(region: rect, screen: screen)
            } else {
                presentVersionAlert(feature: "录屏", version: "15.0")
            }
        case .scroll:
            if #available(macOS 14.0, *) {
                LongCaptureController.shared.start(region: rect, screen: screen)
            } else {
                presentVersionAlert(feature: "滚动长截图", version: "14.0")
            }
        default:
            break
        }
    }

    // MARK: - 提示

    private func presentVersionAlert(feature: String, version: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "\(feature)需要更高版本的 macOS"
        alert.informativeText = "此功能需要 macOS \(version) 或更高版本，当前系统不支持。"
        alert.runModal()
    }
}

// MARK: - 菜单动态刷新（录制/拼接状态）

extension AppDelegate: NSMenuDelegate {

    func menuNeedsUpdate(_ menu: NSMenu) {
        if #available(macOS 15.0, *) {
            recordMenuItem?.title = RecordingController.shared.isRecording ? "停止录屏" : "录屏（区域）"
        } else {
            recordMenuItem?.title = "录屏（需 macOS 15）"
        }
        if #available(macOS 14.0, *) {
            longCaptureMenuItem?.title = LongCaptureController.shared.isActive
                ? "完成滚动截图" : "滚动长截图"
        } else {
            longCaptureMenuItem?.title = "滚动长截图（需 macOS 14）"
        }
        autoLaunchMenuItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}
