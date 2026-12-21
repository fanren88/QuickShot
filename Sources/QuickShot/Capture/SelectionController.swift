import AppKit
import Carbon.HIToolbox

/// 截图选区流程控制器：冻结所有屏幕 → 每屏一个遮罩窗口 → 橡皮筋选区 → 确认/取消
@MainActor
final class SelectionController {

    enum Mode { case screenshot, ocr, recording, scroll }
    enum Phase { case idle, dragging, selected }
    enum Handle: Int, CaseIterable { case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left }

    // MARK: - 状态

    private(set) var mode: Mode = .screenshot
    private(set) var phase: Phase = .idle
    private(set) var editing = false
    /// 选区（AppKit 全局坐标，点单位）
    private(set) var selectionRect: CGRect = .zero
    /// 悬停高亮的窗口（仅 idle 阶段）
    private(set) var hoveredWindowRect: CGRect?
    /// 录屏 / 滚动截图：选区确认后回调（遮罩已关闭、屏幕已恢复实时）
    var onRegionPicked: ((Mode, CGRect, NSScreen) -> Void)?

    private var screens: [CapturedScreen] = []
    private var overlays: [OverlayWindow] = []
    private var activeIndex = 0
    private var dragOrigin = NSPoint.zero
    private var dragWindowCandidate: CGRect?
    private var handleDrag: Handle?
    private var keyMonitor: Any?

    // MARK: - 流程

    func begin(mode: Mode) async {
        guard overlays.isEmpty, !editing else { return }
        let signposter = Perf.signposter
        let state = signposter.beginInterval("selection.begin", id: signposter.makeSignpostID())
        defer { signposter.endInterval("selection.begin", state) }

        let captured: [CapturedScreen]
        do {
            captured = try await CaptureEngine.captureDisplays()
        } catch {
            CaptureEngine.presentPermissionAlert()
            return
        }

        self.mode = mode
        self.screens = captured
        phase = .idle
        selectionRect = .zero
        hoveredWindowRect = nil
        NSApp.activate(ignoringOtherApps: true)

        for (index, capturedScreen) in captured.enumerated() {
            let view = SelectionView(controller: self, captured: capturedScreen)
            let window = OverlayWindow(contentView: view)
            window.setFrame(capturedScreen.screen.frame, display: false)
            overlays.append(window)
            if capturedScreen.screen == NSScreen.main {
                activeIndex = index
            }
        }
        for (index, window) in overlays.enumerated() {
            if index == activeIndex {
                window.makeKeyAndOrderFront(nil)
            } else {
                window.orderFrontRegardless()
            }
        }
        installMonitor()
    }

    func confirm() {
        guard phase == .selected else { return }
        let clamped = selectionRect.intersection(activeScreenFrame)
        guard !clamped.isNull, clamped.width >= 4, clamped.height >= 4 else {
            cancel()
            return
        }

        switch mode {
        case .recording, .scroll:
            // 录屏 / 滚动截图：关闭遮罩恢复实时画面，把区域交给对应控制器
            removeMonitor()
            guard screens.indices.contains(activeIndex) else { cancel(); return }
            let screen = screens[activeIndex].screen
            dismiss()
            onRegionPicked?(mode, clamped, screen)

        case .ocr:
            // OCR 模式：立即关闭遮罩恢复实时画面，弹出「识别中…」面板再异步识别
            guard let image = cropSelection() else { cancel(); return }
            removeMonitor()
            dismiss()
            OCRPanelController.shared.showLoading()
            Task { @MainActor in
                let text = (try? await OCRService.recognize(image)) ?? ""
                OCRPanelController.shared.update(text: text)
            }

        case .screenshot:
            guard let image = cropSelection() else { cancel(); return }
            removeMonitor()
            // 截图模式：遮罩转为「冻结背景」，编辑器浮在上层
            activeView?.hideConfirmBar()
            editing = true
            phase = .selected
            for window in overlays {
                window.ignoresMouseEvents = true
                (window.contentView as? SelectionView)?.needsDisplay = true
            }
            let rect = selectionRect
            let displayScale = CGFloat(image.width) / max(rect.width, 1)
            EditorWindowController.shared.present(baseImage: image,
                                                  displayScale: displayScale,
                                                  selectionGlobalRect: rect) { [weak self] _ in
                self?.dismiss()
            }
        }
    }

    func cancel() {
        removeMonitor()
        dismiss()
    }

    private func dismiss() {
        for window in overlays {
            window.orderOut(nil)
        }
        overlays.removeAll()
        screens.removeAll()
        editing = false
        phase = .idle
        selectionRect = .zero
        hoveredWindowRect = nil
        handleDrag = nil
    }

    private func installMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, !self.editing else { return event }
            switch event.keyCode {
            case UInt16(kVK_Escape):
                self.cancel()
                return nil
            case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
                if self.phase == .selected {
                    self.confirm()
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

    // MARK: - 选区几何

    private var activeScreenFrame: CGRect {
        guard screens.indices.contains(activeIndex) else { return NSScreen.screens.first?.frame ?? .zero }
        return screens[activeIndex].screen.frame
    }

    private var activeView: SelectionView? {
        overlays.indices.contains(activeIndex) ? overlays[activeIndex].contentView as? SelectionView : nil
    }

    private func index(ofScreenContaining point: NSPoint) -> Int? {
        screens.firstIndex { $0.screen.frame.contains(point) }
    }

    /// 命中可高亮窗口（z 序从前往后）
    private func windowRect(at point: NSPoint) -> CGRect? {
        for captured in screens {
            if let rect = captured.windowRects.first(where: { $0.contains(point) }) {
                return rect
            }
        }
        return nil
    }

    // MARK: - 交互（由 SelectionView 回调）

    func beginDrag(at global: NSPoint) {
        if let index = index(ofScreenContaining: global) {
            activeIndex = index
        }
        dragOrigin = global
        dragWindowCandidate = phase == .idle ? windowRect(at: global) : nil
        hoveredWindowRect = nil
        phase = .dragging
        selectionRect = CGRect(origin: global, size: .zero)
        activeView?.hideConfirmBar()
        redrawAll()
    }

    func updateDrag(to global: NSPoint) {
        guard phase == .dragging else { return }
        let clamped = clamp(global, to: activeScreenFrame)
        selectionRect = Geometry.normalized(CGRect(origin: dragOrigin, size: .zero).union(
            CGRect(x: min(dragOrigin.x, clamped.x), y: min(dragOrigin.y, clamped.y),
                   width: abs(clamped.x - dragOrigin.x), height: abs(clamped.y - dragOrigin.y))))
        redrawAll()
    }

    func endDrag() {
        guard phase == .dragging else { return }
        if selectionRect.width < 8 || selectionRect.height < 8 {
            if let windowRect = dragWindowCandidate {
                // 单击窗口：直接框选该窗口
                selectionRect = windowRect
                activeIndex = index(ofScreenContaining: windowRect.midX_y) ?? activeIndex
                phase = .selected
                activeView?.showConfirmBar()
            } else {
                phase = .idle
                selectionRect = .zero
            }
        } else {
            phase = .selected
            activeView?.showConfirmBar()
        }
        dragWindowCandidate = nil
        redrawAll()
    }

    func updateHover(at global: NSPoint) {
        guard phase == .idle, !editing else { return }
        let rect = windowRect(at: global)
        if rect != hoveredWindowRect {
            hoveredWindowRect = rect
            redrawAll()
        }
    }

    func beginHandleDrag(_ handle: Handle) {
        handleDrag = handle
    }

    func updateHandleDrag(to global: NSPoint) {
        guard let handle = handleDrag else { return }
        let clamped = clamp(global, to: activeScreenFrame)
        var rect = selectionRect
        switch handle {
        case .topLeft: rect = CGRect(x: clamped.x, y: clamped.y, width: selectionRect.maxX - clamped.x, height: selectionRect.maxY - clamped.y)
        case .top: rect = CGRect(x: selectionRect.minX, y: clamped.y, width: selectionRect.width, height: selectionRect.maxY - clamped.y)
        case .topRight: rect = CGRect(x: selectionRect.minX, y: clamped.y, width: clamped.x - selectionRect.minX, height: selectionRect.maxY - clamped.y)
        case .right: rect = CGRect(x: selectionRect.minX, y: selectionRect.minY, width: clamped.x - selectionRect.minX, height: selectionRect.height)
        case .bottomRight: rect = CGRect(x: selectionRect.minX, y: selectionRect.minY, width: clamped.x - selectionRect.minX, height: clamped.y - selectionRect.minY)
        case .bottom: rect = CGRect(x: selectionRect.minX, y: selectionRect.minY, width: selectionRect.width, height: clamped.y - selectionRect.minY)
        case .bottomLeft: rect = CGRect(x: clamped.x, y: selectionRect.minY, width: selectionRect.maxX - clamped.x, height: clamped.y - selectionRect.minY)
        case .left: rect = CGRect(x: clamped.x, y: selectionRect.minY, width: selectionRect.maxX - clamped.x, height: selectionRect.height)
        }
        selectionRect = Geometry.normalized(rect)
        activeView?.layoutConfirmBar()
        redrawAll()
    }

    func endHandleDrag() {
        handleDrag = nil
    }

    /// 双击选区内 → 确认
    func tryConfirmIfInsideSelection(_ global: NSPoint) -> Bool {
        guard phase == .selected, selectionRect.insetBy(dx: -2, dy: -2).contains(global) else { return false }
        confirm()
        return true
    }

    // MARK: - 工具

    private func clamp(_ point: NSPoint, to frame: CGRect) -> NSPoint {
        NSPoint(x: min(max(point.x, frame.minX), frame.maxX),
                y: min(max(point.y, frame.minY), frame.maxY))
    }

    private func redrawAll() {
        for window in overlays {
            (window.contentView as? SelectionView)?.needsDisplay = true
        }
    }

    private func cropSelection() -> CGImage? {
        guard screens.indices.contains(activeIndex) else { return nil }
        let captured = screens[activeIndex]
        let frame = captured.screen.frame
        let clampedRect = selectionRect.intersection(frame)
        guard !clampedRect.isNull else { return nil }
        let pixelRect = Geometry.pixelRect(forGlobalRect: clampedRect,
                                           screenFrame: frame,
                                           pixelSize: CGSize(width: captured.image.width, height: captured.image.height))
        let imageBounds = CGRect(x: 0, y: 0, width: captured.image.width, height: captured.image.height)
        return captured.image.cropping(to: pixelRect.intersection(imageBounds))
    }
}

private extension CGRect {
    var midX_y: NSPoint { NSPoint(x: midX, y: midY) }
}

/// 冻结遮罩窗口：无边框、置顶、可成为 key window
final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    init(contentView view: NSView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                   styleMask: [.borderless],
                   backing: .buffered,
                   defer: false)
        contentView = view
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        level = NSWindow.Level(rawValue: 500)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        acceptsMouseMovedEvents = true
    }
}
