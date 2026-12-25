import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit

enum RecordingError: LocalizedError {
    case requiresMacOS15
    case displayNotFound
    case notPermitted
    case notRecording

    var errorDescription: String? {
        switch self {
        case .requiresMacOS15: return L10n.text("录屏功能需要 macOS 15 或更高版本。", "Screen recording requires macOS 15 or later.")
        case .displayNotFound: return L10n.text("未找到对应的显示器。", "Display not found.")
        case .notPermitted: return L10n.text("没有屏幕录制权限，请在系统设置中授权。", "Allow Screen Recording in System Settings.")
        case .notRecording: return L10n.text("当前没有进行中的录制。", "No recording is in progress.")
        }
    }
}

/// 录屏会话：SCStream（sourceRect 区域裁剪，原生缩放）+ SCRecordingOutput（直接写 H.264 MP4）
@available(macOS 15.0, *)
final class ScreenRecorder: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {

    struct Options {
        var includeMic: Bool
        var fps: Int
    }

    private var stream: SCStream?
    private var outputURL: URL?
    private let lock = NSLock()
    private var finishContinuation: CheckedContinuation<URL, Error>?
    private var didFinish = false

    /// 开始录制。region 为 AppKit 全局坐标。
    func start(region: CGRect, screen: NSScreen, options: Options, outputURL: URL) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw RecordingError.notPermitted
        }
        self.outputURL = outputURL

        let content = try await CaptureEngine.shareableContent()
        guard let displayID = CaptureEngine.displayID(of: screen),
              let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw RecordingError.displayNotFound
        }

        // 排除 QuickShot 自己的窗口：录制区域的红色边框线（RegionBorderWindow）
        // 正好在选区边缘，不排除的话会录进视频四周
        let exclusions = [CaptureEngine.ownApplication(in: content)].compactMap { $0 }
        let filter = SCContentFilter(display: display,
                                     excludingApplications: exclusions,
                                     exceptingWindows: [])

        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        // 输出尺寸 = 选区像素尺寸；sourceRect 在显示器本地逻辑坐标系（原点在显示器左上角）
        config.width = max(2, Int(region.width * scale))
        config.height = max(2, Int(region.height * scale))
        config.sourceRect = CGRect(x: region.minX - screen.frame.minX,
                                   y: screen.frame.maxY - region.maxY,
                                   width: region.width,
                                   height: region.height)
        config.showsCursor = true
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        config.queueDepth = 6
        if options.includeMic {
            config.captureMicrophone = true
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)

        let recConfig = SCRecordingOutputConfiguration()
        recConfig.outputURL = outputURL
        recConfig.videoCodecType = .h264
        recConfig.outputFileType = .mp4
        let recordingOutput = SCRecordingOutput(configuration: recConfig, delegate: self)
        // 必须在 startCapture 之前挂载，保证首帧就被写入
        try stream.addRecordingOutput(recordingOutput)

        self.stream = stream
        try await stream.startCapture()
    }

    /// 停止并等待文件写完，返回文件 URL
    func stop() async throws -> URL {
        guard let stream else { throw RecordingError.notRecording }
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if didFinish {
                lock.unlock()
                if let url = outputURL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: RecordingError.notRecording)
                }
                return
            }
            finishContinuation = continuation
            lock.unlock()
            Task.detached { [stream] in
                // stopCapture 会触发 SCRecordingOutput 收尾并回调 delegate
                try? await stream.stopCapture()
            }
        }
    }

    /// 中途异常（比如用户在系统设置里关了权限）
    var onUnexpectedStop: ((Error) -> Void)?

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        if let continuation = takeContinuation() {
            continuation.resume(throwing: error)
        }
        DispatchQueue.main.async { [weak self] in
            self?.onUnexpectedStop?(error)
        }
    }

    // MARK: - SCRecordingOutputDelegate

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        if let continuation = takeContinuation() {
            if let url = outputURL {
                continuation.resume(returning: url)
            } else {
                continuation.resume(throwing: RecordingError.notRecording)
            }
        }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        if let continuation = takeContinuation() {
            continuation.resume(throwing: error)
        }
    }

    /// 取出并标记完成（保证 continuation 只被 resume 一次）
    private func takeContinuation() -> CheckedContinuation<URL, Error>? {
        lock.lock()
        defer { lock.unlock() }
        guard !didFinish else { return nil }
        didFinish = true
        let continuation = finishContinuation
        finishContinuation = nil
        return continuation
    }
}
