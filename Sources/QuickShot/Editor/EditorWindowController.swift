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
    private var copying = false

    // 工具栏元素引用
    private var toolButtons: [AnnotationTool: NSButton] = [:]
    private var colorButton: NSButton?
    private weak var paletteAnchor: NSButton?
    private var palettePopover: NSPopover?
    private var swatchButtons: [SwatchButton] = []
    private var widthButton: NSButton?
    private let maskTools: [AnnotationTool] = [.mosaic, .solidMask]
    private var maskTool: AnnotationTool = .mosaic
    private let widthPresets: [CGFloat] = [2, 4, 8]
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
            self?.refreshWidthButton(width)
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
        refreshToolStates()
        refreshWidthButton(canvas.lineWidth)
        self.completion = completion

        NSApp.activate(ignoringOtherApps: true)
        editor.makeKeyAndOrderFront(nil)
        editor.makeFirstResponder(canvas)
        installMonitor()
    }

    private var canvas: CanvasView? { contentView?.canvas }

    // MARK: - 结束

    private func finish(_ outcome: EditorOutcome) {
        copying = false
        removeMonitor()
        window?.orderOut(nil)
        window = nil
        contentView = nil
        toolButtons.removeAll()
        swatchButtons.removeAll()
        colorButton = nil
        palettePopover?.close()
        palettePopover = nil
        widthButton = nil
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
            guard let canvas = self.canvas else { return event }
            // 正在写标注文字：回车确认文字，Esc 取消这次输入，其余按键交给输入框（含中文输入法）
            if canvas.isEditingText {
                if event.keyCode == UInt16(kVK_Escape) {
                    canvas.cancelTextOverlay()
                    return nil
                }
                if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
                    canvas.commitTextOverlayIfNeeded()
                    return nil
                }
                return event
            }
            if window.firstResponder is NSTextView { return event }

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
        guard !copying, let window, let canvas, let baseImage else { return }
        canvas.commitTextOverlayIfNeeded()
        copying = true
        let changeCount = NSPasteboard.general.changeCount
        let publish: @MainActor (CGImage?) -> Void = { [weak self, weak window] image in
            guard let self, let window, self.window === window else { return }
            self.copying = false
            guard let image, NSPasteboard.general.changeCount == changeCount,
                  PasteboardService.copy(image) else {
                NSSound.beep()
                return
            }
            self.finish(.finished)
        }
        if canvas.document.annotations.isEmpty {
            publish(baseImage)
        } else {
            renderComposite(completion: publish)
        }
    }

    @objc func saveAction() {
        canvas?.commitTextOverlayIfNeeded()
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
        canvas?.commitTextOverlayIfNeeded()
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
        refreshToolStates()
        palettePopover?.close()
    }

    private func showIconOptions(_ options: [(label: String, image: NSImage)], selected: Int?,
                                 action: Selector, from sender: NSButton) {
        guard shouldOpenPalette(from: sender) else { return }
        let panel = NSView(frame: NSRect(x: 0, y: 0, width: 8 + 32 * options.count, height: 40))
        for (index, option) in options.enumerated() {
            let button = NSButton(image: option.image, target: self, action: action)
            BarStyles.prepareIconButton(button, tooltip: option.label)
            button.toolTip = nil
            button.frame = NSRect(x: 6 + index * 32, y: 6, width: 28, height: 28)
            button.tag = index
            button.wantsLayer = true
            button.layer?.cornerRadius = 6
            if index == selected {
                button.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            }
            panel.addSubview(button)
        }
        showPalette(panel, from: sender)
    }

    @objc private func showMaskOptions(_ sender: NSButton) {
        let options = maskTools.map { ($0.displayLabel, BarStyles.maskIcon($0, color: canvas?.color ?? .red)) }
        showIconOptions(options, selected: maskTools.firstIndex(of: maskTool),
                        action: #selector(chooseMask(_:)), from: sender)
    }

    @objc private func chooseMask(_ sender: NSButton) {
        maskTool = maskTools[sender.tag]
        canvas?.tool = maskTool
        refreshToolStates()
        palettePopover?.close()
    }

    @objc private func showWidthOptions(_ sender: NSButton) {
        let options = widthPresets.map { (L10n.text("线宽 \(Int($0)) pt", "Line width \(Int($0)) pt"), widthIcon($0)) }
        let selected = widthPresets.firstIndex { $0 == canvas?.lineWidth }
        showIconOptions(options, selected: selected, action: #selector(chooseWidth(_:)), from: sender)
    }

    @objc private func chooseWidth(_ sender: NSButton) {
        let width = widthPresets[sender.tag]
        canvas?.lineWidth = width
        refreshWidthButton(width)
        palettePopover?.close()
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
            let displayedTool = tool == .mosaic ? maskTool : tool
            if tool == .mosaic {
                button.image = BarStyles.maskIcon(displayedTool, color: canvas?.color ?? .red)
                button.toolTip = L10n.text("马赛克", "Mosaic")
                button.setAccessibilityLabel(L10n.text("马赛克，当前为\(displayedTool.displayLabel)", "Mosaic, \(displayedTool.displayLabel)"))
            }
            let isActive = displayedTool == active
            button.layer?.backgroundColor = isActive
                ? NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor
                : NSColor.clear.cgColor
            button.contentTintColor = tool == .mosaic ? nil : (isActive ? .white : .labelColor)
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

    private func widthIcon(_ width: CGFloat) -> NSImage {
        BarStyles.strokeWidthIcon(lineWidth: 0.5 + width * 0.65)
    }

    private func refreshWidthButton(_ width: CGFloat) {
        let label = L10n.text("线宽 \(Int(width)) pt（点击选择，滚轮微调）", "Line width \(Int(width)) pt (click to choose, scroll to adjust)")
        widthButton?.image = widthIcon(width)
        widthButton?.toolTip = label
        widthButton?.setAccessibilityLabel(label)
    }

    /// 切换调色板弹层（色块下方展开 4×2 色板网格）
    @objc func toggleColorPalette(_ sender: NSButton) {
        guard shouldOpenPalette(from: sender) else { return }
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
        showPalette(container, from: sender)
    }

    private func shouldOpenPalette(from sender: NSButton) -> Bool {
        guard let popover = palettePopover, popover.isShown else { return true }
        let sameButton = paletteAnchor === sender
        popover.close()
        return !sameButton
    }

    private func showPalette(_ container: NSView, from sender: NSButton) {
        let controller = NSViewController()
        controller.view = container
        let popover = NSPopover()
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        paletteAnchor = sender
        palettePopover = popover
    }

    // MARK: - 工具栏构建（EditorContentView 回调）

    func buildToolbar(into stack: NSStackView) {
        // 工具按钮
        for tool in AnnotationTool.allCases where tool != .solidMask {
            let button = BarStyles.iconButton(image: BarStyles.toolIcon(tool), tooltip: tool.displayLabel)
            button.target = self
            button.action = tool == .mosaic ? #selector(showMaskOptions(_:)) : #selector(selectTool(_:))
            button.wantsLayer = true
            button.layer?.cornerRadius = 6
            stack.addArrangedSubview(button)
            toolButtons[tool] = button
        }
        stack.addView(BarStyles.separator(), in: .leading)

        // 颜色：只显示当前颜色色块，点击弹出调色板（对齐 Snipaste 交互）
        let color = BarStyles.colorDotButton(color: (canvas?.color ?? .red).nsColor,
                                             tooltip: L10n.text("标注颜色", "Annotation color"))
        color.target = self
        color.action = #selector(toggleColorPalette(_:))
        stack.addArrangedSubview(color)
        colorButton = color
        stack.addView(BarStyles.separator(), in: .leading)

        let width = BarStyles.iconButton(image: widthIcon(4), tooltip: L10n.text("线宽", "Line width"))
        width.target = self
        width.action = #selector(showWidthOptions(_:))
        stack.addArrangedSubview(width)
        widthButton = width
        stack.addView(BarStyles.separator(), in: .leading)

        // 撤销重做
        let undo = BarStyles.iconButton(image: BarStyles.symbol("arrow.counterclockwise", fallbacks: ["arrow.uturn.backward"], text: L10n.text("撤销", "Undo")),
                                        tooltip: L10n.text("撤销 ⌘Z", "Undo ⌘Z"))
        undo.target = self
        undo.action = #selector(undoAction)
        undo.isEnabled = false
        stack.addArrangedSubview(undo)
        undoButton = undo

        let redo = BarStyles.iconButton(image: BarStyles.symbol("arrow.clockwise", fallbacks: ["arrow.uturn.forward"], text: L10n.text("重做", "Redo")),
                                        tooltip: L10n.text("重做 ⇧⌘Z", "Redo ⇧⌘Z"))
        redo.target = self
        redo.action = #selector(redoAction)
        redo.isEnabled = false
        stack.addArrangedSubview(redo)
        redoButton = redo

    }

    func buildActionBar(into stack: NSStackView) {
        // Snipaste 式图标动作栏（无文字按钮）
        let cancel = BarStyles.iconActionButton(symbolName: "xmark", fallbacks: ["x"], text: "×",
                                                tooltip: L10n.text("取消 (Esc)", "Cancel (Esc)"), primary: false)
        cancel.target = self
        cancel.action = #selector(cancelAction)
        stack.addArrangedSubview(cancel)

        let pin = BarStyles.iconActionButton(symbolName: "pin", fallbacks: ["pin.fill", "pinned"], text: L10n.text("钉", "Pin"),
                                             tooltip: L10n.text("贴图（钉在屏幕上）", "Pin to screen"), primary: false)
        pin.target = self
        pin.action = #selector(pinAction)
        stack.addArrangedSubview(pin)

        let save = BarStyles.iconActionButton(symbolName: "square.and.arrow.down", fallbacks: ["arrow.down.folder"], text: L10n.text("存", "Save"),
                                              tooltip: L10n.text("保存 PNG (⌘S)", "Save PNG (⌘S)"), primary: false)
        save.target = self
        save.action = #selector(saveAction)
        stack.addArrangedSubview(save)

        let copy = BarStyles.iconActionButton(symbolName: "doc.on.doc", fallbacks: ["doc.on.clipboard", "doc"], text: L10n.text("复", "Copy"),
                                              tooltip: L10n.text("复制到剪贴板 (Enter)", "Copy to clipboard (Enter)"), primary: true)
        copy.target = self
        copy.action = #selector(copyAction)
        stack.addArrangedSubview(copy)
    }
}

extension AnnotationTool {
    var displayLabel: String {
        switch self {
        case .select: return L10n.text("移动", "Move")
        case .arrow: return L10n.text("箭头", "Arrow")
        case .rectangle: return L10n.text("矩形", "Rectangle")
        case .ellipse: return L10n.text("椭圆", "Ellipse")
        case .pen: return L10n.text("画笔", "Pen")
        case .text: return L10n.text("文字", "Text")
        case .counter: return L10n.text("序号", "Number")
        case .mosaic: return L10n.text("像素格", "Pixelate")
        case .solidMask: return L10n.text("实心色块", "Solid block")
        case .highlight: return L10n.text("高亮", "Highlight")
        }
    }
}

/// 编辑器窗口：无边框、可成为 key / main window，否则无法输入文字
final class EditorWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 编辑器内容：画布铺满 + 顶部工具栏 + 底部动作栏（浮动）
final class EditorContentView: NSView {

    override var isFlipped: Bool { true }

    let canvas: CanvasView
    private unowned let controller: EditorWindowController
    private var toolChip: NSVisualEffectView?
    private var actionChip: NSVisualEffectView?
    private var actionSize: NSSize = .zero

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

        // 右下角动作栏
        let actionStack = NSStackView()
        actionStack.orientation = .horizontal
        actionStack.spacing = 8
        actionStack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        controller.buildActionBar(into: actionStack)
        actionSize = actionStack.fittingSize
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
        // 先收窄边距，仅在选区放不下完整动作栏时等比缩小。
        guard !bounds.isEmpty, actionSize.width > 0, actionSize.height > 0 else { return }
        let scale = min(1, bounds.width / actionSize.width, bounds.height / actionSize.height)
        let width = actionSize.width * scale
        let height = actionSize.height * scale
        actionChip.frame = NSRect(x: max(0, bounds.width - width - 10),
                                  y: max(0, bounds.height - height - 10),
                                  width: width, height: height)
        actionChip.bounds = NSRect(origin: .zero, size: actionSize)
    }
}
