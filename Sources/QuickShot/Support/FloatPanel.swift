import AppKit

/// 浮动工具面板（毛玻璃 chip，不抢焦点，可成为 key window 以支持 Esc）
final class FloatPanel: NSPanel {

    override var canBecomeKey: Bool { true }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                    styleMask: [.borderless, .nonactivatingPanel],
                    backing: .buffered,
                    defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = NSWindow.Level(rawValue: 620)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
    }

    /// 用 NSStackView 内容组装 chip 并设置面板尺寸
    func setChip(_ stack: NSStackView) {
        let size = stack.fittingSize
        let chip = BarStyles.chipContainer(width: size.width, height: size.height)
        stack.frame = NSRect(origin: .zero, size: size)
        chip.addSubview(stack)
        contentView = chip
        setContentSize(size)
    }
}

/// 面板定位：优先放在 rect 下方，放不下则上方
enum PanelPlacement {

    static func place(_ panel: NSWindow, near rect: CGRect, on screen: NSScreen, margin: CGFloat = 12) {
        let size = panel.frame.size
        let visible = screen.visibleFrame
        var x = rect.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        var y = rect.minY - size.height - margin
        if y < visible.minY + 8 {
            y = rect.maxY + margin
        }
        if y + size.height > visible.maxY - 8 {
            y = visible.minY + 8
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

/// 区域边框指示窗（不拦截鼠标）
final class RegionBorderWindow: NSWindow {

    init(frame: CGRect, color: NSColor) {
        super.init(contentRect: frame,
                   styleMask: [.borderless],
                   backing: .buffered,
                   defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        level = NSWindow.Level(rawValue: 550)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let border = NSView(frame: NSRect(origin: .zero, size: frame.size))
        border.autoresizingMask = [.width, .height]
        border.wantsLayer = true
        border.layer?.borderColor = color.cgColor
        border.layer?.borderWidth = 2
        contentView = border
    }
}
