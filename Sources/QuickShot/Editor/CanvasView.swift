import AppKit
import Carbon.HIToolbox

/// 画布：承载底图 + 标注的鼠标交互与绘制
final class CanvasView: NSView {

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    let document = AnnotationDocument()
    private(set) var selectedID: UUID?

    // 当前工具状态（由编辑器工具栏更新）
    var tool: AnnotationTool = .arrow {
        didSet {
            if tool != .select { selectedID = nil }
            if oldValue == .text, tool != .text { commitTextOverlayIfNeeded() }
            needsDisplay = true
        }
    }

    /// 正在画布上输入标注文字
    var isEditingText: Bool { textField != nil }
    var color: AnnotationColor = .red
    var lineWidth: CGFloat = 4

    let baseImage: CGImage
    private let painter: AnnotationPainter
    private let baseNSImage: NSImage

    var onDocumentChanged: (() -> Void)?

    private var dragStart: CGPoint?
    private var draft: Annotation?
    private var penPoints: [CGPoint] = []
    private var lastMovePoint: NSPoint?
    private var isMovingAnnotation = false
    private var textField: NSTextField?
    private var textHost: NSView?

    init(baseImage: CGImage, canvasSize: CGSize) {
        self.baseImage = baseImage
        self.painter = AnnotationPainter(baseImage: baseImage, canvasWidth: canvasSize.width)
        self.baseNSImage = NSImage(cgImage: baseImage, size: canvasSize)
        super.init(frame: CGRect(origin: .zero, size: canvasSize))
        document.onDidChange = { [weak self] in
            self?.needsDisplay = true
            self?.onDocumentChanged?()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        baseNSImage.draw(in: bounds)
        painter.drawAll(annotations: document.annotations, draft: draft, in: bounds)
        if let selectedID,
           let annotation = document.annotations.first(where: { $0.id == selectedID }) {
            drawSelectionBorder(for: annotation)
        }
    }

    private func drawSelectionBorder(for annotation: Annotation) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = annotation.bounds().insetBy(dx: -2, dy: -2)
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.stroke(rect)
        ctx.restoreGState()
    }

    // MARK: - 鼠标交互

    override func mouseDown(with event: NSEvent) {
        if isEditingText {
            commitTextOverlayIfNeeded()
        }
        let point = convert(event.locationInWindow, from: nil)

        switch tool {
        case .text:
            placeTextOverlay(at: point)
            return
        case .counter:
            let annotation = AnnotationFactory.make(tool: .counter, color: color, lineWidth: lineWidth,
                                              from: point, to: point, number: document.nextCounter)
            if let annotation { document.add(annotation) }
        case .select:
            selectedID = hitTestAnnotation(at: point)?.id
            if selectedID != nil {
                document.beginMove()
                isMovingAnnotation = true
                lastMovePoint = point
            }
            needsDisplay = true
        case .pen:
            window?.makeFirstResponder(self)
            penPoints = [point]
        default:
            window?.makeFirstResponder(self)
            dragStart = point
            draft = nil
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch tool {
        case .select:
            guard selectedID != nil else { return }
            if let last = lastMovePoint {
                let delta = CGSize(width: point.x - last.x, height: point.y - last.y)
                document.applyMove(id: selectedID!, delta: delta)
            }
            lastMovePoint = point
        case .pen:
            if let last = penPoints.last, hypot(point.x - last.x, point.y - last.y) < 2 { return }
            penPoints.append(point)
            draft = Annotation(color: color, lineWidth: lineWidth, kind: .pen(points: penPoints))
            needsDisplay = true
        default:
            guard let start = dragStart else { return }
            draft = AnnotationFactory.make(tool: tool, color: color, lineWidth: lineWidth,
                                    from: start, to: point)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch tool {
        case .select:
            isMovingAnnotation = false
            lastMovePoint = nil
        case .pen:
            if penPoints.count >= 2 {
                document.add(Annotation(color: color, lineWidth: lineWidth, kind: .pen(points: penPoints)))
            }
            penPoints = []
            draft = nil
            needsDisplay = true
        default:
            if let draft {
                document.add(draft)
            }
            dragStart = nil
            self.draft = nil
            needsDisplay = true
        }
    }

    var onLineWidthChanged: ((CGFloat) -> Void)?

    /// 滚轮调节画笔粗细（对齐 Snipaste：画布上滚动即可 1-12pt 连续调节）
    override func scrollWheel(with event: NSEvent) {
        guard abs(event.deltaY) > 0.01 else { return }
        let next = min(max(lineWidth + (event.deltaY > 0 ? 1 : -1), 1), 12)
        if next != lineWidth {
            lineWidth = next
            onLineWidthChanged?(lineWidth)
        }
    }

    // MARK: - 键盘（Delete 删除选中）

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case UInt16(kVK_Delete), UInt16(kVK_ForwardDelete):
            deleteSelected()
        default:
            super.keyDown(with: event)
        }
    }

    func deleteSelected() {
        guard let selectedID else { return }
        document.remove(id: selectedID)
        self.selectedID = nil
        needsDisplay = true
    }

    func undo() {
        selectedID = nil
        document.undo()
    }

    func redo() {
        selectedID = nil
        document.redo()
    }

    // MARK: - 命中测试

    private func hitTestAnnotation(at point: NSPoint) -> Annotation? {
        for annotation in document.annotations.reversed() {
            if annotation.bounds().contains(point) {
                return annotation
            }
        }
        return nil
    }

    // MARK: - 文字输入

    private func placeTextOverlay(at point: CGPoint) {
        commitTextOverlayIfNeeded()
        guard let host = superview else { return }

        let fontSize = AnnotationFactory.textFontSize(lineWidth: lineWidth)
        let boxHeight = max(30, fontSize + 14)
        let boxWidth: CGFloat = 240
        var origin = convert(point, to: host)
        origin.x = min(max(6, origin.x), max(6, host.bounds.width - boxWidth - 6))
        origin.y = min(max(6, origin.y), max(6, host.bounds.height - boxHeight - 6))

        let box = TextEditBox(frame: NSRect(origin: origin, size: NSSize(width: boxWidth, height: boxHeight)))
        box.layer?.borderColor = color.nsColor.cgColor

        let field = NSTextField(frame: box.bounds.insetBy(dx: 8, dy: 5))
        field.font = NSFont.boldSystemFont(ofSize: fontSize)
        field.textColor = color.nsColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = L10n.text("输入标注文字", "Enter text")
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self
        field.target = self
        field.action = #selector(commitTextOverlay(_:))
        box.addSubview(field)
        // 挂到编辑器内容视图上，避免被顶部工具栏挡住，也避开 flipped 画布对输入法的影响
        host.addSubview(box, positioned: .above, relativeTo: nil)

        textHost = box
        textField = field

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(field)
    }

    @objc func commitTextOverlay(_ sender: Any?) {
        commitTextOverlayIfNeeded()
    }

    func cancelTextOverlay() {
        textField = nil
        textHost?.removeFromSuperview()
        textHost = nil
        window?.makeFirstResponder(self)
    }

    func commitTextOverlayIfNeeded() {
        guard let field = textField else { return }
        let string = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = textHost
        textField = nil
        textHost = nil

        var anchor = CGPoint.zero
        if let host, let superview {
            let textOrigin = NSPoint(x: host.frame.minX + 8, y: host.frame.minY + 5)
            anchor = convert(textOrigin, from: superview)
        }
        host?.removeFromSuperview()
        window?.makeFirstResponder(self)

        if !string.isEmpty,
           let annotation = AnnotationFactory.make(tool: .text, color: color, lineWidth: lineWidth,
                                             from: anchor, to: anchor, text: string) {
            document.add(annotation)
        }
    }
}

extension CanvasView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelTextOverlay()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitTextOverlayIfNeeded()
            return true
        }
        return false
    }
}

/// 标注文字输入框：不翻转坐标系，方便输入法和光标正常工作
private final class TextEditBox: NSView {
    override var isFlipped: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.94).cgColor
        layer?.borderWidth = 1.5
        layer?.cornerRadius = 5
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }
}
