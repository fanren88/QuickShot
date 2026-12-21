import AppKit

/// 取色：系统放大镜 → 展示色卡（HEX/RGB/中文色名）
@MainActor
final class ColorPickerService {

    func begin() {
        let sampler = NSColorSampler()
        sampler.show { [weak self] color in
            guard let color else { return }
            Task { @MainActor in
                self?.presentPanel(for: color)
            }
        }
    }

    private func presentPanel(for color: NSColor) {
        ColorPanelController.shared.show(color: color)
    }
}

/// 取色结果面板
@MainActor
final class ColorPanelController {

    static let shared = ColorPanelController()

    private var panel: NSPanel?

    func show(color: NSColor) {
        let device = color.usingColorSpace(.deviceRGB) ?? color
        let name = NamedColors.nearest(to: device)
        let hex = String(format: "#%02X%02X%02X",
                         Int(round(device.redComponent * 255)),
                         Int(round(device.greenComponent * 255)),
                         Int(round(device.blueComponent * 255)))
        let rgb = String(format: "rgb(%d, %d, %d)",
                         Int(round(device.redComponent * 255)),
                         Int(round(device.greenComponent * 255)),
                         Int(round(device.blueComponent * 255)))

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 232),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered,
                            defer: false)
        panel.title = "取色"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 212))

        let swatch = NSView(frame: NSRect(x: 16, y: 128, width: 248, height: 68))
        swatch.wantsLayer = true
        swatch.layer?.backgroundColor = device.cgColor
        swatch.layer?.cornerRadius = 10
        swatch.layer?.borderWidth = 1
        swatch.layer?.borderColor = NSColor.black.withAlphaComponent(0.2).cgColor
        content.addSubview(swatch)

        let nameLabel = NSTextField(labelWithString: name)
        nameLabel.font = NSFont.systemFont(ofSize: 17, weight: .semibold)
        nameLabel.frame = NSRect(x: 16, y: 96, width: 248, height: 24)
        content.addSubview(nameLabel)

        let hexLabel = NSTextField(labelWithString: hex)
        hexLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        hexLabel.textColor = .secondaryLabelColor
        hexLabel.frame = NSRect(x: 16, y: 70, width: 248, height: 20)
        content.addSubview(hexLabel)

        let rgbLabel = NSTextField(labelWithString: rgb)
        rgbLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        rgbLabel.textColor = .secondaryLabelColor
        rgbLabel.frame = NSRect(x: 16, y: 46, width: 248, height: 20)
        content.addSubview(rgbLabel)

        let copyHex = BarStyles.actionButton(title: "复制 HEX", primary: true)
        copyHex.frame = NSRect(x: 16, y: 8, width: 112, height: 28)
        copyHex.onAction = { PasteboardService.copyText(hex) }
        content.addSubview(copyHex)

        let copyRGB = BarStyles.actionButton(title: "复制 RGB")
        copyRGB.frame = NSRect(x: 136, y: 8, width: 128, height: 28)
        copyRGB.onAction = { PasteboardService.copyText(rgb) }
        content.addSubview(copyRGB)

        panel.contentView = content

        // 主屏顶部居中显示
        if let mainScreen = NSScreen.main {
            let x = mainScreen.visibleFrame.midX - 140
            let y = mainScreen.visibleFrame.maxY - 260
            panel.setFrameOrigin(NSPoint(x: x, y: max(y, mainScreen.visibleFrame.minY)))
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }
}
