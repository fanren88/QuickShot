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

/// 贴图窗口：置顶、跨 Space、可拖动、滚轮缩放
final class PinWindow: NSWindow {

    override var canBecomeKey: Bool { true }

    private let imageView = NSImageView()
    private let image: CGImage
    private let naturalSize: NSSize
    private var scale: CGFloat = 1
    let pinToolbar = PinToolbar()
    private var dragStartGlobal: NSPoint?

    init(image: CGImage, scale pixelScale: CGFloat) {
        self.image = image
        // 原始大小 = 截图时的视觉大小
        self.naturalSize = NSSize(width: CGFloat(image.width) / pixelScale,
                                  height: CGFloat(image.height) / pixelScale)
        super.init(contentRect: NSRect(origin: .zero, size: naturalSize),
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = NSWindow.Level(rawValue: 600)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = false

        let content = PinContentView()
        content.wantsLayer = true
        content.layer?.borderColor = NSColor.black.withAlphaComponent(0.3).cgColor
        content.layer?.borderWidth = 1
        content.layer?.cornerRadius = 6
        content.layer?.masksToBounds = true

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
        let size = pinToolbar.fittingSize
        pinToolbar.setFrameSize(size)
        pinToolbar.setFrameOrigin(NSPoint(x: frame.width - size.width - 8, y: 8))
    }

    func zoom(by factor: CGFloat) {
        let newScale = min(max(scale * factor, 0.25), 4)
        guard abs(newScale - scale) > 0.001 else { return }
        let anchorRatio = NSPoint(x: frame.midX, y: frame.midY)
        scale = newScale
        let size = NSSize(width: naturalSize.width * scale, height: naturalSize.height * scale)
        var newFrame = frame
        newFrame.size = size
        newFrame.origin.x = anchorRatio.x - size.width / 2
        newFrame.origin.y = anchorRatio.y - size.height / 2
        setFrame(newFrame, display: true, animate: false)
        layoutToolbar()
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

/// 贴图内容视图：拖动窗口 + 悬停工具条
final class PinContentView: NSView {

    var pin: PinWindow?

    private var trackingArea: NSTrackingArea?
    private var dragOrigin: NSPoint?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        dragOrigin = event.locationInWindow
        pin?.pinToolbar.isHidden = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = dragOrigin, let window else { return }
        let current = event.locationInWindow
        let delta = CGSize(width: current.x - origin.x, height: current.y - origin.y)
        window.setFrameOrigin(NSPoint(x: window.frame.origin.x + delta.width,
                                      y: window.frame.origin.y + delta.height))
    }

    override func mouseEntered(with event: NSEvent) {
        pin?.pinToolbar.isHidden = false
    }

    override func mouseExited(with event: NSEvent) {
        pin?.pinToolbar.isHidden = true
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
