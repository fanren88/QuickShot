import AppKit
import AVFoundation
import Carbon.HIToolbox

/// 录屏流程：选区确认 → 设置栏（麦克风/帧率/开始）→ 录制（红色边框 + 计时栏）→ 保存
@available(macOS 15.0, *)
@MainActor
final class RecordingController {

    static let shared = RecordingController()

    private(set) var isRecording = false

    private var region: CGRect = .zero
    private var screen: NSScreen?
    private var tempURL: URL?

    private var optionsPanel: FloatPanel?
    private var optionsView: RecordingOptionsView?
    private var barPanel: FloatPanel?
    private var barView: RecordingBarView?
    private var borderWindow: RegionBorderWindow?
    private var recorder: ScreenRecorder?
    private var timer: Timer?
    private var keyMonitor: Any?
    private var startedAt: Date?

    // MARK: - 选区完成入口

    func prepare(region: CGRect, screen: NSScreen) {
        guard !isRecording else { return }
        self.region = region
        self.screen = screen

        let view = RecordingOptionsView()
        view.onStart = { [weak self] in self?.startRecording() }
        view.onCancel = { [weak self] in self?.cancelPending() }
        view.onMicToggle = { [weak self] wanted in self?.handleMicToggle(wanted: wanted) }
        optionsView = view

        let panel = FloatPanel()
        panel.setChip(view)
        PanelPlacement.place(panel, near: region, on: screen)
        panel.makeKeyAndOrderFront(nil)
        optionsPanel = panel

        installMonitor()
    }

    // MARK: - 开始 / 停止

    private func startRecording() {
        guard let screen else { return }
        removeMonitor()
        optionsPanel?.orderOut(nil)
        optionsPanel = nil

        let options = ScreenRecorder.Options(includeMic: optionsView?.micEnabled ?? false,
                                             fps: optionsView?.fps ?? 30)
        optionsView = nil

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickShot-recording-\(SaveService.dateFormatter.string(from: Date())).mp4")
        tempURL = url

        let recorder = ScreenRecorder()
        recorder.onUnexpectedStop = { [weak self] _ in
            Task { @MainActor in
                self?.recordingDidEnd()
                self?.recorder = nil
            }
        }
        self.recorder = recorder

        Task { @MainActor in
            do {
                try await recorder.start(region: region, screen: screen, options: options, outputURL: url)
                recordingDidBegin()
            } catch {
                self.recorder = nil
                self.tempURL = nil
                Self.showAlert(L10n.text("无法开始录屏", "Couldn’t start recording"), error)
            }
        }
    }

    private func recordingDidBegin() {
        guard let screen else { return }
        isRecording = true
        startedAt = Date()

        // 红色边框标示录制区域
        let border = RegionBorderWindow(frame: region, color: NSColor.systemRed)
        border.orderFrontRegardless()
        borderWindow = border

        // 计时栏
        let view = RecordingBarView()
        view.onStop = { [weak self] in self?.stop() }
        barView = view
        let panel = FloatPanel()
        panel.setChip(view)
        PanelPlacement.place(panel, near: region, on: screen)
        panel.orderFrontRegardless()
        barPanel = panel

        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tickTimer()
            }
        }
    }

    func stop() {
        guard isRecording else { return }
        let recorder = recorder
        guard let recorder else {
            recordingDidEnd()
            return
        }
        Task { @MainActor in
            do {
                let url = try await recorder.stop()
                recordingDidEnd()
                SaveService.saveMovie(from: url, attachedTo: nil) { [weak self] _ in
                    self?.tempURL = nil
                }
            } catch {
                recordingDidEnd()
                Self.showAlert(L10n.text("录屏结束失败", "Couldn’t finish recording"), error)
                if let tempURL {
                    try? FileManager.default.removeItem(at: tempURL)
                }
                self.tempURL = nil
            }
            self.recorder = nil
        }
    }

    private func recordingDidEnd() {
        isRecording = false
        startedAt = nil
        timer?.invalidate()
        timer = nil
        barPanel?.orderOut(nil)
        barPanel = nil
        barView = nil
        borderWindow?.orderOut(nil)
        borderWindow = nil
    }

    private func cancelPending() {
        removeMonitor()
        optionsPanel?.orderOut(nil)
        optionsPanel = nil
        optionsView = nil
        region = .zero
        screen = nil
    }

    // MARK: - 麦克风权限

    private func handleMicToggle(wanted: Bool) {
        guard let view = optionsView else { return }
        guard wanted else {
            view.setMic(enabled: false)
            return
        }
        Task { @MainActor in
            let granted = await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
            view.setMic(enabled: granted)
        }
    }

    // MARK: - 计时

    private func tickTimer() {
        guard let startedAt else { return }
        let elapsed = Date().timeIntervalSince(startedAt)
        barView?.update(elapsed: elapsed)
    }

    // MARK: - Esc（设置栏阶段）

    private func installMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, event.keyCode == UInt16(kVK_Escape) else { return event }
            self.cancelPending()
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private static func showAlert(_ text: String, _ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = text
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}

// MARK: - 录制设置栏

final class RecordingOptionsView: NSStackView {

    var onStart: (() -> Void)?
    var onCancel: (() -> Void)?
    var onMicToggle: ((Bool) -> Void)?

    private(set) var micEnabled = false
    private(set) var fps = 30

    private let micButton = BarStyles.actionButton(title: "")
    private lazy var fpsControl = NSSegmentedControl(labels: ["15 fps", "30 fps"],
                                                     trackingMode: .selectOne,
                                                     target: self,
                                                     action: #selector(fpsChanged(_:)))

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 8
        edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)

        micButton.target = self
        micButton.action = #selector(micTapped)
        updateMicTitle()
        addArrangedSubview(micButton)

        fpsControl.selectedSegment = 1
        addArrangedSubview(fpsControl)

        addView(BarStyles.separator(), in: .leading)

        let cancelButton = BarStyles.actionButton(title: L10n.text("取消", "Cancel"))
        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        addArrangedSubview(cancelButton)

        let startButton = BarStyles.actionButton(title: L10n.text("●  开始录制", "●  Record"), primary: true)
        startButton.target = self
        startButton.action = #selector(startTapped)
        addArrangedSubview(startButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    func setMic(enabled: Bool) {
        micEnabled = enabled
        updateMicTitle()
    }

    private func updateMicTitle() {
        BarStyles.applyTitle(to: micButton,
                             text: micEnabled ? L10n.text("🎙  麦克风：开", "🎙  Mic on") : L10n.text("🎙  麦克风：关", "🎙  Mic off"),
                             primary: micEnabled)
    }

    @objc private func micTapped() {
        onMicToggle?(!micEnabled)
    }

    @objc private func fpsChanged(_ sender: NSSegmentedControl) {
        fps = sender.selectedSegment == 0 ? 15 : 30
    }

    @objc private func cancelTapped() { onCancel?() }
    @objc private func startTapped() { onStart?() }
}

// MARK: - 录制中工具栏（计时 + 停止）

final class RecordingBarView: NSStackView {

    var onStop: (() -> Void)?

    private let timeLabel = NSTextField(labelWithString: "00:00")

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 10
        edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)

        let dot = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 5
        addArrangedSubview(dot)

        timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        timeLabel.textColor = .white
        addArrangedSubview(timeLabel)

        let stopButton = BarStyles.actionButton(title: L10n.text("⏹  停止", "⏹  Stop"), primary: true)
        stopButton.target = self
        stopButton.action = #selector(stopTapped)
        addArrangedSubview(stopButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    func update(elapsed: TimeInterval) {
        let total = Int(elapsed)
        timeLabel.stringValue = String(format: "%02d:%02d", total / 60, total % 60)
    }

    @objc private func stopTapped() { onStop?() }
}
