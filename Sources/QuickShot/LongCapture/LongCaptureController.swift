import AppKit
import Carbon.HIToolbox

/// 滚动长截图会话：固定区域高频轮询截图 → 帧匹配拼接 → 预览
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

    /// 轮询间隔（高频采集 = 相邻帧滚动量小 = 匹配可靠，是滚动截图的关键）
    private let pollInterval: UInt64 = 80_000_000
    /// 最大拼接高度（安全上限，超过自动完成）
    private let maxHeight = 60000

    // MARK: - 入口

    func start(region: CGRect, screen: NSScreen) {
        guard !isActive else { return }
        isActive = true
        self.region = region
        self.screen = screen

        Task { @MainActor in
            await stitcher.reset()
            do {
                let snapshotter = try await DisplaySnapshotter(screen: screen)
                self.snapshotter = snapshotter
                self.regionPixelRect = Geometry.pixelRect(
                    forGlobalRect: region,
                    screenFrame: screen.frame,
                    pixelSize: CGSize(width: Int(screen.frame.width * screen.backingScaleFactor),
                                      height: Int(screen.frame.height * screen.backingScaleFactor)))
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
                    await self.process(displayFrame)
                }
                if await self.stitcher.totalHeight > self.maxHeight {
                    self.finish()
                    return
                }
                try? await Task.sleep(nanoseconds: self.pollInterval)
            }
        }
    }

    /// 拼接计算在 Stitcher actor（后台线程）执行，主线程只刷 UI
    private func process(_ displayFrame: CGImage) async {
        let bounds = CGRect(x: 0, y: 0, width: displayFrame.width, height: displayFrame.height)
        let cropRect = regionPixelRect.intersection(bounds)
        guard !cropRect.isNull, cropRect.width >= 4, cropRect.height >= 4,
              let frame = displayFrame.cropping(to: cropRect) else { return }
        let outcome = await stitcher.append(frame)
        let height = await stitcher.totalHeight
        barView?.update(height: height, warning: outcome == .jumped)
    }

    // MARK: - 结束

    func finish() {
        // 先持有 screen 再收尾（endSession 会清空它）
        let screen = self.screen
        endSession()
        isActive = false
        guard let screen else { return }
        let stitcher = self.stitcher
        Task { @MainActor in
            guard let image = await stitcher.composeImage() else { return }
            LongPreviewPanelController.shared.show(image: image, displayScale: screen.backingScaleFactor)
        }
    }

    func cancel() {
        endSession()
        isActive = false
        let stitcher = self.stitcher
        Task { await stitcher.reset() }
    }

    /// 关闭会话 UI 与循环
    private func endSession() {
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
    }
}

// MARK: - 长截图工具栏

final class LongCaptureBarView: NSStackView {

    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?

    private let statusLabel = NSTextField(labelWithString: L10n.text("已拼接 0 px", "Captured 0 px"))

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 10
        edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)

        statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .white
        statusLabel.alignment = .center
        // 固定宽度：数字增长（0 → 60000）不改变工具栏尺寸，文字不会被裁
        statusLabel.widthAnchor.constraint(equalToConstant: 210).isActive = true
        addArrangedSubview(statusLabel)

        let cancelButton = BarStyles.actionButton(title: L10n.text("取消", "Cancel"))
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        addArrangedSubview(cancelButton)

        let finishButton = BarStyles.actionButton(title: L10n.text("✓  完成", "✓  Done"), primary: true)
        finishButton.target = self
        finishButton.action = #selector(finishTapped)
        addArrangedSubview(finishButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    func update(height: Int, warning: Bool) {
        statusLabel.stringValue = warning
            ? L10n.text("已拼接 \(height) px · 请放慢滚动", "\(height) px · Scroll more slowly")
            : L10n.text("已拼接 \(height) px", "Captured \(height) px")
    }

    @objc private func finishTapped() { onFinish?() }
    @objc private func cancelTapped() { onCancel?() }
}
