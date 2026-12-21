import AppKit

/// 单屏选区视图：绘制冻结画面 + 遮罩 + 选区 + 手柄 + 确认栏
final class SelectionView: NSView {

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private unowned let controller: SelectionController
    private let captured: CapturedScreen
    private let frozenImage: NSImage
    private var trackingArea: NSTrackingArea?
    private var confirmBar: ConfirmBarView?

    private let handleRadius: CGFloat = 6

    init(controller: SelectionController, captured: CapturedScreen) {
        self.controller = controller
        self.captured = captured
        let frame = captured.screen.frame
        self.frozenImage = NSImage(cgImage: captured.image,
                                   size: NSSize(width: frame.width, height: frame.height))
        super.init(frame: NSRect(x: 0, y: 0, width: frame.width, height: frame.height))
        autoresizingMask = [.width, .height]
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    // MARK: - 坐标换算（本视图 flipped，窗口 == 屏幕 frame）

    private var screenFrame: CGRect { captured.screen.frame }

    private func toGlobal(_ p: NSPoint) -> NSPoint {
        NSPoint(x: p.x + screenFrame.minX, y: screenFrame.maxY - p.y)
    }

    private func toLocal(_ p: NSPoint) -> NSPoint {
        NSPoint(x: p.x - screenFrame.minX, y: screenFrame.maxY - p.y)
    }

    private func localRect(fromGlobal r: CGRect) -> CGRect {
        CGRect(x: r.minX - screenFrame.minX,
               y: screenFrame.maxY - r.maxY,
               width: r.width,
               height: r.height)
    }

    private func globalRect(fromLocal r: CGRect) -> CGRect {
        CGRect(x: r.minX + screenFrame.minX,
               y: screenFrame.maxY - r.maxY,
               width: r.width,
               height: r.height)
    }

    // MARK: - 交互

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private func globalMouse(with event: NSEvent) -> NSPoint {
        toGlobal(convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        guard !controller.editing else { return }
        window?.makeKey()
        let global = globalMouse(with: event)

        if controller.phase == .selected {
            if let handle = hitHandle(at: global) {
                controller.beginHandleDrag(handle)
                return
            }
            if event.clickCount >= 2, controller.tryConfirmIfInsideSelection(global) {
                return
            }
            // 点击选区外 → 重新框选
            if controller.selectionRect.insetBy(dx: -2, dy: -2).contains(global) {
                return
            }
        }
        controller.beginDrag(at: global)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !controller.editing else { return }
        let global = globalMouse(with: event)
        if controller.phase == .selected {
            controller.updateHandleDrag(to: global)
        } else {
            controller.updateDrag(to: global)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard !controller.editing else { return }
        if controller.phase == .selected {
            controller.endHandleDrag()
        } else {
            controller.endDrag()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard !controller.editing else { return }
        let global = globalMouse(with: event)
        controller.updateHover(at: global)
        updateCursor(at: global)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !controller.editing else { return }
        controller.cancel()
    }

    private func updateCursor(at global: NSPoint) {
        if controller.phase == .selected, let handle = hitHandle(at: global) {
            cursor(for: handle).set()
        } else if controller.phase == .selected, controller.selectionRect.contains(global) {
            NSCursor.arrow.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    private func cursor(for handle: SelectionController.Handle) -> NSCursor {
        switch handle {
        case .topLeft, .bottomRight: return Self.diagonalCursor(dx: 1, dy: -1)
        case .topRight, .bottomLeft: return Self.diagonalCursor(dx: 1, dy: 1)
        case .top, .bottom: return NSCursor.resizeUpDown
        case .left, .right: return NSCursor.resizeLeftRight
        }
    }

    /// 自绘对角双向箭头光标（AppKit 未公开对角 resize 光标）
    private static func diagonalCursor(dx: CGFloat, dy: CGFloat) -> NSCursor {
        let side: CGFloat = 16
        let image = NSImage(size: NSSize(width: side, height: side))
        image.lockFocus()

        let center = NSPoint(x: side / 2, y: side / 2)
        let halfLength: CGFloat = 5.5
        let length = hypot(dx, dy)
        let ux = dx / length, uy = dy / length
        let px = -uy, py = ux // 垂直向量
        let start = NSPoint(x: center.x - ux * halfLength, y: center.y - uy * halfLength)
        let end = NSPoint(x: center.x + ux * halfLength, y: center.y + uy * halfLength)

        NSColor.labelColor.setStroke()
        NSColor.labelColor.setFill()
        let line = NSBezierPath()
        line.move(to: start)
        line.line(to: end)
        line.lineWidth = 2
        line.lineCapStyle = .round
        line.stroke()

        for (tip, dxSign) in [(end, CGFloat(1)), (start, CGFloat(-1))] {
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: tip.x, y: tip.y))
            arrow.line(to: NSPoint(x: tip.x - dxSign * ux * 4 + px * 2,
                                    y: tip.y - dxSign * uy * 4 + py * 2))
            arrow.line(to: NSPoint(x: tip.x - dxSign * ux * 4 - px * 2,
                                    y: tip.y - dxSign * uy * 4 - py * 2))
            arrow.close()
            arrow.fill()
        }

        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: 8, y: 8))
    }

    private func hitHandle(at global: NSPoint) -> SelectionController.Handle? {
        let rect = localRect(fromGlobal: controller.selectionRect)
        for handle in SelectionController.Handle.allCases {
            let center = handleCenter(handle, in: rect)
            let area = CGRect(x: center.x - handleRadius - 3,
                              y: center.y - handleRadius - 3,
                              width: (handleRadius + 3) * 2,
                              height: (handleRadius + 3) * 2)
            if area.contains(toLocal(global)) {
                return handle
            }
        }
        return nil
    }

    private func handleCenter(_ handle: SelectionController.Handle, in rect: CGRect) -> NSPoint {
        switch handle {
        case .topLeft: return NSPoint(x: rect.minX, y: rect.minY)
        case .top: return NSPoint(x: rect.midX, y: rect.minY)
        case .topRight: return NSPoint(x: rect.maxX, y: rect.minY)
        case .right: return NSPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return NSPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: return NSPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: return NSPoint(x: rect.minX, y: rect.maxY)
        case .left: return NSPoint(x: rect.minX, y: rect.midY)
        }
    }

    // MARK: - 确认栏

    func showConfirmBar() {
        if confirmBar == nil {
            let bar = ConfirmBarView(controller: controller)
            addSubview(bar)
            confirmBar = bar
        }
        layoutConfirmBar()
    }

    func hideConfirmBar() {
        confirmBar?.removeFromSuperview()
        confirmBar = nil
    }

    func layoutConfirmBar() {
        guard let bar = confirmBar else { return }
        let rect = localRect(fromGlobal: controller.selectionRect)
        let size = bar.intrinsicSize
        var origin = NSPoint(x: rect.minX, y: rect.minY - size.height - 10)
        if origin.y < 8 {
            origin.y = rect.maxY + 10
        }
        if origin.x < 8 { origin.x = 8 }
        if origin.x + size.width > bounds.maxX - 8 {
            origin.x = bounds.maxX - 8 - size.width
        }
        bar.frame = NSRect(origin: origin, size: size)
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        frozenImage.draw(in: bounds)

        let selectionGlobal = controller.selectionRect
        let onThisScreen = !selectionGlobal.isNull && selectionGlobal.intersects(screenFrame)
        let selection = onThisScreen ? localRect(fromGlobal: selectionGlobal) : .zero

        if controller.editing {
            // 编辑器在上方，遮罩加深以突出编辑区域
            dim(ctx: ctx, outsideOf: selection, alpha: 0.55)
        } else if onThisScreen {
            dim(ctx: ctx, outsideOf: selection, alpha: 0.45)
        } else {
            dim(ctx: ctx, outsideOf: .zero, alpha: 0.45)
        }

        if !controller.editing, controller.phase == .idle,
           let hover = controller.hoveredWindowRect, hover.intersects(screenFrame) {
            drawHoverHighlight(ctx: ctx, rect: localRect(fromGlobal: hover))
        }

        if onThisScreen {
            if controller.phase == .dragging {
                drawBorder(ctx: ctx, rect: selection)
                drawSizeLabel(rect: selection)
            } else if controller.phase == .selected {
                drawBorder(ctx: ctx, rect: selection)
                if !controller.editing {
                    drawHandles(ctx: ctx, rect: selection)
                }
            }
        }
    }

    private func dim(ctx: CGContext, outsideOf rect: CGRect, alpha: CGFloat) {
        let path = CGMutablePath()
        path.addRect(bounds)
        if !rect.isNull, !rect.isEmpty, rect.width > 0.5, rect.height > 0.5 {
            path.addRect(rect)
        }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }

    private func drawBorder(ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(rect)
        ctx.restoreGState()
    }

    private func drawHoverHighlight(ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor)
        ctx.fill(rect)
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(rect)
        // 四角刻度
        let length: CGFloat = 14
        ctx.setLineWidth(2.5)
        ctx.setLineCap(.square)
        let corners = [(NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: 1, y: 1)),
                       (NSPoint(x: rect.maxX, y: rect.minY), NSPoint(x: -1, y: 1)),
                       (NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: 1, y: -1)),
                       (NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: -1, y: -1))]
        for (origin, dir) in corners {
            ctx.move(to: origin)
            ctx.addLine(to: NSPoint(x: origin.x + dir.x * length, y: origin.y))
            ctx.move(to: origin)
            ctx.addLine(to: NSPoint(x: origin.x, y: origin.y + dir.y * length))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawHandles(ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2,
                      color: NSColor.black.withAlphaComponent(0.35).cgColor)
        for handle in SelectionController.Handle.allCases {
            let center = handleCenter(handle, in: rect)
            let frame = CGRect(x: center.x - handleRadius, y: center.y - handleRadius,
                               width: handleRadius * 2, height: handleRadius * 2)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: frame)
        }
        ctx.restoreGState()
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.25).cgColor)
        ctx.setLineWidth(1)
        for handle in SelectionController.Handle.allCases {
            let center = handleCenter(handle, in: rect)
            let frame = CGRect(x: center.x - handleRadius, y: center.y - handleRadius,
                               width: handleRadius * 2, height: handleRadius * 2)
            ctx.strokeEllipse(in: frame)
        }
    }

    private func drawSizeLabel(rect: CGRect) {
        let text = "\(Int(controller.selectionRect.width)) × \(Int(controller.selectionRect.height))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let textSize = string.size()
        let chipWidth = textSize.width + 16
        let chipHeight = textSize.height + 8
        var origin = NSPoint(x: rect.minX, y: rect.minY - chipHeight - 8)
        if origin.y < 8 { origin.y = rect.minY + 8 }
        if origin.x + chipWidth > bounds.maxX - 8 { origin.x = bounds.maxX - 8 - chipWidth }

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        let chip = NSBezierPath(roundedRect: NSRect(origin: origin, size: NSSize(width: chipWidth, height: chipHeight)),
                                xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.75).setFill()
        chip.fill()
        ctx.restoreGState()
        string.draw(at: NSPoint(x: origin.x + 8, y: origin.y + 4))
    }
}

/// 选区确认栏：尺寸标签 + 取消 / 完成
final class ConfirmBarView: NSView {

    private unowned let controller: SelectionController
    private let sizeLabel = NSTextField(labelWithString: "")
    private let cancelButton = NSButton(title: "✕ 取消", target: nil, action: nil)
    private let confirmButton = NSButton(title: "✓ 完成", target: nil, action: nil)

    private let barHeight: CGFloat = 34
    private let buttonWidth: CGFloat = 74

    init(controller: SelectionController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        layer?.cornerRadius = 8

        sizeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        sizeLabel.textColor = .white
        sizeLabel.alignment = .center
        addSubview(sizeLabel)

        styleButton(cancelButton, title: "✕  取消", background: NSColor(white: 0.22, alpha: 0.9))
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        addSubview(cancelButton)

        styleButton(confirmButton, title: "✓  完成", background: NSColor.controlAccentColor)
        confirmButton.target = self
        confirmButton.action = #selector(confirmTapped)
        addSubview(confirmButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    override var isFlipped: Bool { true }

    /// 尺寸 = 标签宽 + 两个按钮 + 间距；同时刷新标签内容
    var intrinsicSize: NSSize {
        sizeLabel.stringValue = "\(Int(controller.selectionRect.width)) × \(Int(controller.selectionRect.height))"
        sizeLabel.sizeToFit()
        let labelWidth = max(sizeLabel.fittingSize.width, 60)
        let width = 10 + labelWidth + 8 + buttonWidth + 8 + buttonWidth + 10
        return NSSize(width: width, height: barHeight)
    }

    override func layout() {
        super.layout()
        let labelWidth = max(sizeLabel.fittingSize.width, 60)
        let labelHeight: CGFloat = 17
        sizeLabel.frame = NSRect(x: 10, y: (barHeight - labelHeight) / 2,
                                 width: labelWidth, height: labelHeight)
        let buttonHeight: CGFloat = 24
        cancelButton.frame = NSRect(x: 10 + labelWidth + 8,
                                     y: (barHeight - buttonHeight) / 2,
                                     width: buttonWidth, height: buttonHeight)
        confirmButton.frame = NSRect(x: cancelButton.frame.maxX + 8,
                                      y: (barHeight - buttonHeight) / 2,
                                      width: buttonWidth, height: buttonHeight)
    }

    private func styleButton(_ button: NSButton, title: String, background: NSColor) {
        button.title = title
        button.bezelStyle = .rounded
        button.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        button.wantsLayer = true
        button.layer?.backgroundColor = background.cgColor
        button.layer?.cornerRadius = 6
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: style
        ])
    }

    @objc private func cancelTapped() { controller.cancel() }
    @objc private func confirmTapped() { controller.confirm() }
}
