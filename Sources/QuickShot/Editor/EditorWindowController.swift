import AppKit
import Carbon.HIToolbox

enum EditorOutcome {
    case finished   // 复制/保存/贴图完成
    case cancelled  // 用户取消
}

/// 标注编辑器：浮在冻结背景之上的窗口，含工具栏与动作栏
@MainActor
final class EditorWindowController {

    static let shared = EditorWindowController()

    private var window: EditorWindow?
    private var contentView: EditorContentView?
    private var completion: ((EditorOutcome) -> Void)?
    private var keyMonitor: Any?
    private var baseImage: CGImage?

    // 工具栏元素引用
    private var toolButtons: [AnnotationTool: NSButton] = [:]
    private var colorButton: NSButton?
    private var colorPopover: NSPopover?
    private var swatchButtons: [SwatchButton] = []
    private var widthControl: NSSegmentedControl?
    private var undoButton: NSButton?
    private var redoButton: NSButton?

    // MARK: - 展示

    func present(baseImage: CGImage,
                  displayScale: CGFloat,
                  selectionGlobalRect: CGRect,
                  completion: @escaping (EditorOutcome) -> Void) {
        let signposter = Perf.signposter
        let state = signposter.beginInterval("editor.present", id: signposter.makeSignpostID())
        defer { signposter.endInterval("editor.present", state) }

        if window != nil {
            finish(.cancelled)
        }
        self.baseImage = baseImage

        let canvas = CanvasView(baseImage: baseImage, canvasSize: selectionGlobalRect.size)
        canvas.color = .red
        canvas.tool = .arrow
        canvas.onDocumentChanged = { [weak self] in
            self?.refreshUndoState()
        }
        canvas.onLineWidthChanged = { [weak self] width in
            self?.syncWidthControl(to: width)
        }
        let content = EditorContentView(canvas: canvas, controller: self)

        let editor = EditorWindow(contentRect: selectionGlobalRect,
                                  styleMask: [.borderless],
                                  backing: .buffered,
                                  defer: false)
        editor.contentView = content
        editor.backgroundColor = .clear
        editor.isOpaque = true
        editor.hasShadow = false
        editor.level = NSWindow.Level(rawValue: 550)
        editor.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        self.window = editor
        self.contentView = content
        self.completion = completion

        editor.makeKeyAndOrderFront(nil)
        editor.makeFirstResponder(canvas)
        installMonitor()
    }

    private var canvas: CanvasView? { contentView?.canvas }

    // MARK: - 结束

    private func finish(_ outcome: EditorOutcome) {
        removeMonitor()
        window?.orderOut(nil)
        window = nil
        contentView = nil
        toolButtons.removeAll()
        swatchButtons.removeAll()
        colorButton = nil
        colorPopover = nil
        widthControl = nil
        undoButton = nil
        redoButton = nil
        baseImage = nil
        completion?(outcome)
        completion = nil
    }

    // MARK: - 快捷键

    private func installMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            // 文字输入时全部放行
            if window.firstResponder is NSTextView { return event }
            guard let canvas = self.canvas else { return event }

            switch event.keyCode {
            case UInt16(kVK_Escape):
                self.cancelAction()
                return nil
            case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
                self.copyAction()
                return nil
            case UInt16(kVK_Delete), UInt16(kVK_ForwardDelete):
                canvas.deleteSelected()
                return nil
            case UInt16(kVK_ANSI_Z):
                if event.modifierFlags.contains(.command) {
                    if event.modifierFlags.contains(.shift) {
                        canvas.redo()
                    } else {
                        canvas.undo()
                    }
                    return nil
                }
            case UInt16(kVK_ANSI_S):
                if event.modifierFlags.contains(.command) {
                    self.saveAction()
                    return nil
                }
            default:
                break
            }
            return event
        }
    }

    private func removeMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    // MARK: - 动作

    @objc func cancelAction() {
        finish(.cancelled)
    }

    @objc func copyAction() {
        renderComposite { [weak self] image in
            guard let self else { return }
            if let image {
                PasteboardService.copy(image)
                self.finish(.finished)
            } else {
                self.finish(.cancelled)
            }
        }
    }

    @objc func saveAction() {
        renderComposite { [weak self] image in
            guard let self else { return }
            guard let image, let window = self.window else {
                self.finish(.cancelled)
                return
            }
            SaveService.savePanel(for: image, attachedTo: window) { [weak self] saved in
                if saved {
                    self?.finish(.finished)
                }
            }
        }
    }

    @objc func pinAction() {
        guard let frame = window?.frame, let canvas else { return }
        let origin = frame.origin
        let canvasWidth = canvas.bounds.width
        renderComposite { [weak self] image in
            guard let self, let image else { return }
            let scale = CGFloat(image.width) / max(canvasWidth, 1)
            self.finish(.finished)
            PinManager.shared.add(image: image, at: origin, scale: scale)
        }
    }

    /// 后台线程合成最终图片（大图渲染不再阻塞主线程），完成后回主线程
    private func renderComposite(completion: @escaping @MainActor (CGImage?) -> Void) {
        guard let canvas, let baseImage else {
            completion(nil)
            return
        }
        let annotations = canvas.document.annotations
        let canvasSize = canvas.bounds.size
        Task.detached(priority: .userInitiated) {
            let signposter = Perf.signposter
            let state = signposter.beginInterval("renderComposite", id: signposter.makeSignpostID())
            let image = AnnotationPainter.render(baseImage: baseImage,
                                                 annotations: annotations,
                                                 canvasSize: canvasSize)
            signposter.endInterval("renderComposite", state)
            await MainActor.run {
                completion(image)
            }
        }
    }

    // MARK: - 工具栏回调

    @objc func selectTool(_ sender: NSButton) {
        guard let tool = AnnotationTool.allCases.first(where: { toolButtons[$0] === sender }) else { return }
        canvas?.tool = tool
        refreshToolStates()
    }

    @objc func selectColor(_ sender: SwatchButton) {
        canvas?.color = sender.annotationColor
        refreshSwatchStates()
        refreshColorButton()
        colorPopover?.close()
    }

    @objc func widthChanged(_ sender: NSSegmentedControl) {
        let widths: [CGFloat] = [2, 4, 8]
        guard sender.selectedSegment >= 0, sender.selectedSegment < widths.count else { return }
        canvas?.lineWidth = widths[sender.selectedSegment]
    }

    /// 滚轮调节后把「细中粗」控件同步到最接近的档位
    private func syncWidthControl(to width: CGFloat) {
        let widths: [CGFloat] = [2, 4, 8]
        var nearest = 0
        var best = CGFloat.greatestFiniteMagnitude
        for (index, candidate) in widths.enumerated() where abs(candidate - width) < best {
            best = abs(candidate - width)
            nearest = index
        }
        widthControl?.selectedSegment = nearest
    }

    @objc func undoAction() {
        canvas?.undo()
    }

    @objc func redoAction() {
        canvas?.redo()
    }

    private func refreshUndoState() {
        let document = canvas?.document
        undoButton?.isEnabled = document?.canUndo ?? false
        redoButton?.isEnabled = document?.canRedo ?? false
    }

    // MARK: - 工具栏状态刷新

    func refreshToolStates() {
        let active = canvas?.tool
        for (tool, button) in toolButtons {
            let isActive = tool == active
            button.layer?.backgroundColor = isActive
                ? NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor
                : NSColor.clear.cgColor
            button.contentTintColor = isActive ? .white : .labelColor
        }
    }

    private func refreshSwatchStates() {
        let active = canvas?.color
        for swatch in swatchButtons {
            swatch.setSelected(swatch.annotationColor == active)
        }
    }

    private func refreshColorButton() {
        let active = canvas?.color ?? .red
        colorButton?.layer?.backgroundColor = active.nsColor.cgColor
    }

    /// 切换调色板弹层（色块下方展开 4×2 色板网格）
    @objc func toggleColorPalette(_ sender: NSButton) {
        if colorPopover?.isShown == true {
            colorPopover?.close()
            return
        }
        swatchButtons.removeAll()
        let item: CGFloat = 22
        let gap: CGFloat = 6
        let columns = 4
        let rows = (AnnotationColor.palette.count + columns - 1) / columns
        let width = CGFloat(columns) * item + CGFloat(columns + 1) * gap
        let height = CGFloat(rows) * item + CGFloat(rows + 1) * gap
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(white: 0.18, alpha: 1).cgColor
        container.layer?.cornerRadius = 8
        for (index, annotationColor) in AnnotationColor.palette.enumerated() {
            let swatch = SwatchButton(annotationColor: annotationColor,
                                      target: self,
                                      action: #selector(selectColor(_:)))
            swatch.frame.origin = NSPoint(x: gap + CGFloat(index % columns) * (item + gap),
                                          y: gap + CGFloat(index / columns) * (item + gap))
            container.addSubview(swatch)
            swatchButtons.append(swatch)
        }
        refreshSwatchStates()

        let controller = NSViewController()
        controller.view = container
        let popover = NSPopover()
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        colorPopover = popover
    }

    // MARK: - 工具栏构建（EditorContentView 回调）

    func buildToolbar(into stack: NSStackView) {
        // 工具按钮
        for tool in AnnotationTool.allCases {
            let button = BarStyles.iconButton(image: BarStyles.toolIcon(tool), tooltip: tool.displayLabel)
            button.target = self
            button.action = #selector(selectTool(_:))
            button.wantsLayer = true
            button.layer?.cornerRadius = 6
            stack.addArrangedSubview(button)
            toolButtons[tool] = button
        }
        stack.addView(BarStyles.separator(), in: .leading)

        // 颜色：只显示当前颜色色块，点击弹出调色板（对齐 Snipaste 交互，
        // 不再常驻一排彩色圆点）
        let color = NSButton(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        color.isBordered = false
        color.refusesFirstResponder = true
        color.wantsLayer = true
        color.layer?.cornerRadius = 11
        color.layer?.borderWidth = 1.5
        color.layer?.borderColor = NSColor.white.withAlphaComponent(0.7).cgColor
        color.toolTip = "标注颜色"
        color.target = self
        color.action = #selector(toggleColorPalette(_:))
        stack.addArrangedSubview(color)
        colorButton = color
        stack.addView(BarStyles.separator(), in: .leading)

        // 线宽
        let width = NSSegmentedControl(labels: ["细", "中", "粗"],
                                        trackingMode: .selectOne,
                                        target: self,
                                        action: #selector(widthChanged(_:)))
        width.selectedSegment = 1
        stack.addArrangedSubview(width)
        widthControl = width

        stack.addView(BarStyles.separator(), in: .leading)

        // 撤销重做
        let undo = BarStyles.iconButton(image: BarStyles.symbol("arrow.counterclockwise", fallbacks: ["arrow.uturn.backward"], text: "撤销"),
                                        tooltip: "撤销 ⌘Z")
        undo.target = self
        undo.action = #selector(undoAction)
        undo.isEnabled = false
        stack.addArrangedSubview(undo)
        undoButton = undo

        let redo = BarStyles.iconButton(image: BarStyles.symbol("arrow.clockwise", fallbacks: ["arrow.uturn.forward"], text: "重做"),
                                        tooltip: "重做 ⇧⌘Z")
        redo.target = self
        redo.action = #selector(redoAction)
        redo.isEnabled = false
        stack.addArrangedSubview(redo)
        redoButton = redo

        refreshToolStates()
        refreshColorButton()
    }

    func buildActionBar(into stack: NSStackView) {
        // Snipaste 式图标动作栏（无文字按钮）
        let cancel = BarStyles.iconActionButton(symbolName: "xmark", fallbacks: ["x"], text: "×",
                                                tooltip: "取消 (Esc)", primary: false)
        cancel.target = self
        cancel.action = #selector(cancelAction)
        stack.addArrangedSubview(cancel)

        let pin = BarStyles.iconActionButton(symbolName: "pin", fallbacks: ["pin.fill", "pinned"], text: "钉",
                                             tooltip: "贴图（钉在屏幕上）", primary: false)
        pin.target = self
        pin.action = #selector(pinAction)
        stack.addArrangedSubview(pin)

        let save = BarStyles.iconActionButton(symbolName: "square.and.arrow.down", fallbacks: ["arrow.down.folder"], text: "存",
                                              tooltip: "保存 PNG (⌘S)", primary: false)
        save.target = self
        save.action = #selector(saveAction)
        stack.addArrangedSubview(save)

        let copy = BarStyles.iconActionButton(symbolName: "doc.on.doc", fallbacks: ["doc.on.clipboard", "doc"], text: "复",
                                              tooltip: "复制到剪贴板 (Enter)", primary: true)
        copy.target = self
        copy.action = #selector(copyAction)
        stack.addArrangedSubview(copy)
    }
}

extension AnnotationTool {
    var displayLabel: String {
        switch self {
        case .select: return "移动"
        case .arrow: return "箭头"
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .pen: return "画笔"
        case .text: return "文字"
        case .counter: return "序号"
        case .mosaic: return "马赛克"
        case .highlight: return "高亮"
        }
    }
}

/// 编辑器窗口：无边框、可成为 key window
final class EditorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// 编辑器内容：画布铺满 + 顶部工具栏 + 底部动作栏（浮动）
final class EditorContentView: NSView {

    override var isFlipped: Bool { true }

    let canvas: CanvasView
    private unowned let controller: EditorWindowController
    private var toolChip: NSVisualEffectView?
    private var actionChip: NSVisualEffectView?

    init(canvas: CanvasView, controller: EditorWindowController) {
        self.canvas = canvas
        self.controller = controller
        super.init(frame: canvas.bounds)
        addSubview(canvas)

        // 顶部工具栏
        let toolStack = NSStackView()
        toolStack.orientation = .horizontal
        toolStack.spacing = 6
        toolStack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        controller.buildToolbar(into: toolStack)
        let toolSize = toolStack.fittingSize
        let toolChip = BarStyles.chipContainer(width: toolSize.width, height: toolSize.height)
        toolChip.addSubview(toolStack)
        toolStack.frame = NSRect(origin: .zero, size: toolSize)
        addSubview(toolChip)
        self.toolChip = toolChip

        // 底部动作栏
        let actionStack = NSStackView()
        actionStack.orientation = .horizontal
        actionStack.spacing = 8
        actionStack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        controller.buildActionBar(into: actionStack)
        let actionSize = actionStack.fittingSize
        let actionChip = BarStyles.chipContainer(width: actionSize.width, height: actionSize.height)
        actionChip.addSubview(actionStack)
        actionStack.frame = NSRect(origin: .zero, size: actionSize)
        addSubview(actionChip)
        self.actionChip = actionChip

        layoutBars()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    override func layout() {
        super.layout()
        canvas.frame = bounds
        layoutBars()
    }

    private func layoutBars() {
        guard let toolChip, let actionChip else { return }
        let toolSize = toolChip.bounds.size
        toolChip.frame.origin = NSPoint(x: (bounds.width - toolSize.width) / 2, y: 10)
        let actionSize = actionChip.bounds.size
        actionChip.frame.origin = NSPoint(x: (bounds.width - actionSize.width) / 2,
                                           y: bounds.height - actionSize.height - 10)
    }
}
