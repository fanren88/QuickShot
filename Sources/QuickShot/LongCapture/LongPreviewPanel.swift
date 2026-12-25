import AppKit

/// 长截图预览面板：可滚动查看拼接结果 + 复制 / 保存
@MainActor
final class LongPreviewPanelController {

    static let shared = LongPreviewPanelController()

    private var panel: NSPanel?
    private var image: CGImage?

    func show(image: CGImage, displayScale: CGFloat) {
        panel?.orderOut(nil)
        self.image = image

        // 预览尺寸：按物理像素/缩放 = 视觉尺寸显示
        let pointSize = CGSize(width: CGFloat(image.width) / displayScale,
                                height: CGFloat(image.height) / displayScale)

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered,
                            defer: false)
        panel.title = L10n.text("滚动长截图预览", "Scrolling Capture Preview")
        panel.level = .floating
        panel.hidesOnDeactivate = false

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 560))

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 56, width: 428, height: 488))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder

        let document = NSView(frame: NSRect(origin: .zero, size: pointSize))
        let imageView = NSImageView(frame: NSRect(origin: .zero, size: pointSize))
        imageView.image = NSImage(cgImage: image, size: pointSize)
        imageView.imageScaling = .scaleNone
        document.addSubview(imageView)
        scroll.documentView = document
        content.addSubview(scroll)

        let copyButton = BarStyles.actionButton(title: L10n.text("复制全部", "Copy All"), primary: true)
        copyButton.frame = NSRect(x: 16, y: 14, width: 120, height: 30)
        copyButton.target = self
        copyButton.action = #selector(copyTapped)
        content.addSubview(copyButton)

        let saveButton = BarStyles.actionButton(title: L10n.text("保存 PNG", "Save PNG"))
        saveButton.frame = NSRect(x: 148, y: 14, width: 110, height: 30)
        saveButton.target = self
        saveButton.action = #selector(saveTapped)
        content.addSubview(saveButton)

        panel.contentView = content
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    @objc private func copyTapped() {
        if let image {
            PasteboardService.copy(image)
        }
    }

    @objc private func saveTapped() {
        guard let image, let panel else { return }
        SaveService.savePanel(for: image, attachedTo: panel) { _ in }
    }
}
