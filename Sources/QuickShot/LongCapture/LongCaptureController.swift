import AppKit
import Carbon.HIToolbox

/// 滚动长截图会话：固定区域轮询截图 → 帧匹配拼接 → 预览
@available(macOS 14.0, *)
@MainActor
final class LongCaptureController {

    static let shared = LongCaptureController()

    private(set) var isActive = false

    private var region: CGRect = .zero
    private var screen: NSScreen?
    private var snapshotter: DisplaySnapshotter?
    private var regionPixelRect: CGRect = .zero
    private let stitcher = Stitcher()

    private var barPanel: FloatPanel?
    private var barView: LongCaptureBarView?
    private var borderWindow: RegionBorderWindow?
    private var loop: Task<Void, Never>?
    private var keyMonitor: Any?

    /// 轮询间隔
    private let pollInterval: UInt64 = 280_000_000
    /// 最大拼接高度（安全上限，超过自动完成）
    private let maxHeight = 60000

    // MARK: - 入口

    func start(region: CGRect, screen: NSScreen) {
        guard !isActive else { return }
        isActive = true
        self.region = region
        self.screen = screen
        stitcher.reset()

        Task { @MainActor in
            do {
                let snapshotter = try await DisplaySnapshotter(screen: screen)
                self.snapshotter = snapshotter
                self.regionPixelRect = Geometry.pixelRect(
                    forGlobalRect: region,
                    screenFrame: screen.frame,
                    pixelSize: CGSize(width: snapshotterPixelWidth, height: snapshotterPixelHeight))
                showBar()
                startLoop()
            } catch {
                self.isActive = false
                self.region = .zero
                self.screen = nil
                CaptureEngine.presentPermissionAlert()
            }
        }
    }

    private var snapshotterPixelWidth: Int {
        Int((screen?.frame.width ?? 0) * (screen?.backingScaleFactor ?? 1))
    }

    private var snapshotterPixelHeight: Int {
        Int((screen?.frame.height ?? 0) * (screen?.backingScaleFactor ?? 1))
    }

    // MARK: - UI

    private func showBar() {
        guard let screen else { return }

        let border = RegionBorderWindow(frame: region, color: NSColor.controlAccentColor)
        border.orderFrontRegardless()
        borderWindow = border

        let view = LongCaptureBarView()
        view.onFinish = { [weak self] in self?.finish() }
        view.onCancel = { [weak self] in self?.cancel() }
        barView = view
        let panel = FloatPanel()
        panel.setChip(view)
        PanelPlacement.place(panel, near: region, on: screen)
        panel.makeKeyAndOrderFront(nil)
        barPanel = panel

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, event.keyCode == UInt16(kVK_Escape) else { return event }
            self.cancel()
            return nil
        }
    }

    // MARK: - 采集循环

    private func startLoop() {
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let snapshotter = self.snapshotter,
                   let displayFrame = try? await snapshotter.capture() {
                    self.process(displayFrame)
                }
                if self.stitcher.totalHeight > self.maxHeight {
                    self.finish()
                    return
                }
                try? await Task.sleep(nanoseconds: self.pollInterval)
            }
        }
    }

    private func process(_ displayFrame: CGImage) {
        let bounds = CGRect(x: 0, y: 0, width: displayFrame.width, height: displayFrame.height)
        let cropRect = regionPixelRect.intersection(bounds)
        guard !cropRect.isNull, cropRect.width >= 4, cropRect.height >= 4,
              let frame = displayFrame.cropping(to: cropRect) else { return }
        _ = stitcher.append(frame)
        barView?.update(height: stitcher.totalHeight)
    }

    // MARK: - 结束

    func finish() {
        // 先取 screen 再收尾：endSession 会清空 screen，
        // 之后再读 self.screen 永远是 nil → 预览被静默跳过（点完成直接消失的根因）
        let screen = self.screen
        let image = endSession()
        isActive = false
        guard let image, let screen else { return }
        LongPreviewPanelController.shared.show(image: image, displayScale: screen.backingScaleFactor)
    }

    func cancel() {
        let _ = endSession()
        isActive = false
    }

    /// 关闭会话 UI 与循环，返回拼接结果（若有）
    private func endSession() -> CGImage? {
        loop?.cancel()
        loop = nil
        snapshotter = nil
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        barPanel?.orderOut(nil)
        barPanel = nil
        barView = nil
        borderWindow?.orderOut(nil)
        borderWindow = nil
        region = .zero
        screen = nil
        return stitcher.composeImage()
    }
}

// MARK: - 长截图工具栏

final class LongCaptureBarView: NSStackView {

    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?

    private let statusLabel = NSTextField(labelWithString: "已拼接 0 px")

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 10
        edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)

        statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .white
        statusLabel.alignment = .center
        // 固定宽度：数字增长（0 → 60000）不改变工具栏尺寸，文字永远不会被裁
        statusLabel.widthAnchor.constraint(equalToConstant: 120).isActive = true
        addArrangedSubview(statusLabel)

        let cancelButton = BarStyles.actionButton(title: "取消")
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        addArrangedSubview(cancelButton)

        let finishButton = BarStyles.actionButton(title: "✓  完成", primary: true)
        finishButton.target = self
        finishButton.action = #selector(finishTapped)
        addArrangedSubview(finishButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    func update(height: Int) {
        statusLabel.stringValue = "已拼接 \(height) px"
    }

    @objc private func finishTapped() { onFinish?() }
    @objc private func cancelTapped() { onCancel?() }
}
