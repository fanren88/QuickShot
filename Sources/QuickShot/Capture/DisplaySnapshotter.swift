import AppKit
import CoreGraphics
import ScreenCaptureKit

/// 单屏高频截图器（滚动长截图轮询用，filter 只取一次）
@available(macOS 14.0, *)
final class DisplaySnapshotter {

    private let filter: SCContentFilter
    private let configuration = SCStreamConfiguration()

    init(screen: NSScreen) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let displayID = CaptureEngine.displayID(of: screen),
              let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.noPermission
        }
        filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        // 与屏幕物理像素一一对应，保证选区像素映射稳定
        configuration.width = Int(screen.frame.width * screen.backingScaleFactor)
        configuration.height = Int(screen.frame.height * screen.backingScaleFactor)
        configuration.showsCursor = true
    }

    /// 截取整屏（物理像素尺寸）
    func capture() async throws -> CGImage {
        try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}
