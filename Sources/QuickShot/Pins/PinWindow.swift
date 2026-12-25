import AppKit

/// 贴图管理
@MainActor
final class PinManager {

    static let shared = PinManager()

    private var pins: [PinWindow] = []

    /// 把图片钉在屏幕上
    /// - Parameters:
    ///   - image: 最终图片（像素）
    ///   - origin: 显示位置（AppKit 全局坐标）
    ///   - scale: 截图时的像素/点比例（用于按原始大小显示）
    func add(image: CGImage, at origin: NSPoint, scale: CGFloat) {
        let pin = PinWindow(image: image, scale: scale)
        pin.setFrameOrigin(origin)
        pin.orderFrontRegardless()
        pins.append(pin)
    }

    func closeAll() {
        for pin in pins {
            pin.close()
        }
        pins.removeAll()
    }

    func remove(_ pin: PinWindow) {
        pin.close()
        pins.removeAll { $0 == pin }
    }
}

/// 贴图窗口：置顶、跨 Space、可拖动、滚轮缩放、双击关闭
final class PinWindow: NSWindow {

    override var canBecomeKey: Bool { true }

    private let imageView = NSImageView()
    private let image: CGImage
    private let naturalSize: NSSize
    private var scale: CGFloat { frame.width / naturalSize.width }
    let pinToolbar = PinToolbar()

    init(image: CGImage, scale pixelScale: CGFloat) {
        self.image = image
        // 原始大小 = 截图时的视觉大小
        self.naturalSize = NSSize(width: CGFloat(image.width) / pixelScale,
                                  height: CGFloat(image.height) / pixelScale)
        super.init(contentRect: NSRect(origin: .zero, size: naturalSize),
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false)
        // PinManager 持有窗口，关闭后由 ARC 释放，避免 AppKit 再释放一次。
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = NSWindow.Level(rawValue: 600)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = false

        let content = PinContentView(frame: NSRect(origin: .zero, size: naturalSize))
        content.wantsLayer = true
        content.layer?.borderColor = NSColor.black.withAlphaComponent(0.3).cgColor
        content.layer?.borderWidth = 1
        content.layer?.cornerRadius = 6
        content.layer?.masksToBounds = true

        imageView.frame = content.bounds
        imageView.image = NSImage(cgImage: image, size: naturalSize)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.autoresizingMask = [.width, .height]
        content.addSubview(imageView)
        contentView = content

        pinToolbar.isHidden = true
        pinToolbar.onCopy = { [weak self] in self?.copyImage() }
        pinToolbar.onSave = { [weak self] in self?.saveImage() }
        pinToolbar.onClose = { [weak self] in
            guard let self else { return }
            PinManager.shared.remove(self)
        }
        content.addSubview(pinToolbar)
        content.pin = self
        layoutToolbar()
    }

    private func layoutToolbar() {
        let size = pinToolbar.toolbarSize
        pinToolbar.setFrameSize(size)
        pinToolbar.setFrameOrigin(NSPoint(x: frame.width - size.width - 8, y: 8))
    }

    func zoom(by factor: CGFloat) {
        let newScale = PinResize.clamp(scale * factor)
        guard abs(newScale - scale) > 0.001 else { return }
        let anchorRatio = NSPoint(x: frame.midX, y: frame.midY)
        let size = NSSize(width: naturalSize.width * newScale, height: naturalSize.height * newScale)
        var newFrame = frame
        newFrame.size = size
        newFrame.origin.x = anchorRatio.x - size.width / 2
        newFrame.origin.y = anchorRatio.y - size.height / 2
        setFrame(newFrame, display: true, animate: false)
        layoutToolbar()
    }

    func resize(_ handle: PinResize, from start: NSRect, delta: CGSize) {
        let next = handle.frame(from: start, delta: delta, naturalSize: naturalSize)
        setFrame(next, display: true, animate: false)
        layoutToolbar()
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.charactersIgnoringModifiers {
        case "+", "=": zoom(by: 1.1)
        case "-": zoom(by: 1 / 1.1)
        default: super.keyDown(with: event)
        }
    }

    func copyImage() {
        PasteboardService.copy(image)
    }

    func saveImage() {
        SaveService.savePanel(for: image, attachedTo: self) { _ in }
    }

    override func scrollWheel(with event: NSEvent) {
        let factor = event.deltaY > 0 ? 1.1 : 1 / 1.1
        zoom(by: factor)
    }
}

/// 贴图工具条（悬停显示：复制 / 保存 / 关闭）
final class PinToolbar: NSView {

    private let stack = NSStackView()
    var toolbarSize: NSSize { stack.fittingSize }

    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onClose: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        layer?.cornerRadius = 8

        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)

        let actions: [(String, () -> Void)] = [
            ("⧉", { [weak self] in self?.onCopy?() ?? () }),
            ("⤓", { [weak self] in self?.onSave?() ?? () }),
            ("✕", { [weak self] in self?.onClose?() ?? () })
        ]
        for (label, handler) in actions {
            let button = NSButton(title: label, target: nil, action: nil)
            button.isBordered = false
            button.refusesFirstResponder = true
            button.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            button.contentTintColor = .white
            button.wantsLayer = true
            button.layer?.cornerRadius = 5
            button.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.15).cgColor
            button.onAction = handler
            stack.addArrangedSubview(button)
        }
        addSubview(stack)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    override func layout() {
        super.layout()
        stack.frame = bounds
    }
}

/// 贴图内容视图：拖动窗口 + 悬停工具条 + 双击关闭
final class PinContentView: NSView {

    weak var pin: PinWindow?
    private var drag: (point: NSPoint, frame: NSRect, handle: PinResize?)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
                                  .activeAlways, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    // 让贴图接收第一次拖动，只有工具栏按钮独立处理点击。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func handle(at event: NSEvent) -> PinResize? {
        PinResize(point: convert(event.locationInWindow, from: nil), size: bounds.size)
    }

    private func updateCursor(_ event: NSEvent) {
        guard let handle = handle(at: event) else { NSCursor.arrow.set(); return }
        if handle.x == 0 { NSCursor.resizeUpDown.set() }
        else if handle.y == 0 { NSCursor.resizeLeftRight.set() }
        else if handle.x == handle.y { ResizeCursor.ascending.set() }
        else { ResizeCursor.descending.set() }
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(event) }
    override func mouseMoved(with event: NSEvent) { updateCursor(event) }

    override func mouseDown(with event: NSEvent) {
        guard let pin else { return }
        pin.makeKey()
        if event.clickCount >= 2 {
            PinManager.shared.remove(pin)
            return
        }
        drag = (pin.convertPoint(toScreen: event.locationInWindow), pin.frame, handle(at: event))
        pin.pinToolbar.isHidden = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag, let pin else { return }
        let point = pin.convertPoint(toScreen: event.locationInWindow)
        let delta = CGSize(width: point.x - drag.point.x, height: point.y - drag.point.y)
        if let handle = drag.handle {
            pin.resize(handle, from: drag.frame, delta: delta)
        } else {
            pin.setFrameOrigin(drag.frame.offsetBy(dx: delta.width, dy: delta.height).origin)
        }
    }

    override func mouseUp(with event: NSEvent) {
        drag = nil
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pin?.pinToolbar.isHidden = !inside
        if inside { updateCursor(event) } else { NSCursor.arrow.set() }
    }

    override func mouseEntered(with event: NSEvent) {
        guard drag == nil else { return }
        pin?.pinToolbar.isHidden = false
        updateCursor(event)
    }

    override func mouseExited(with event: NSEvent) {
        pin?.pinToolbar.isHidden = true
        if drag == nil { NSCursor.arrow.set() }
    }
}

/// NSButton 闭包式 action（swiftui 风格便利封装，绕开 target-selector 样板）
private final class ActionProxy: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invoke() { handler() }
}

private var actionProxyKey: UInt8 = 0

extension NSButton {
    var onAction: (() -> Void)? {
        get { nil }
        set {
            let proxy = newValue.map(ActionProxy.init)
            setAssociatedObject(self, &actionProxyKey, proxy, .OBJC_ASSOCIATION_RETAIN)
            target = proxy
            action = #selector(ActionProxy.invoke)
        }
    }
}

private func setAssociatedObject(_ object: AnyObject, _ key: UnsafeRawPointer,
                                 _ value: AnyObject?, _ policy: objc_AssociationPolicy) {
    objc_setAssociatedObject(object, key, value, policy)
}
