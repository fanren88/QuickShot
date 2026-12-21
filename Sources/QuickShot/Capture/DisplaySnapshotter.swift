import AppKit
import CoreGraphics
import ScreenCaptureKit

/// 单屏高频截图器（滚动长截图轮询用，filter 只取一次）
@available(macOS 14.0, *)
final class DisplaySnapshotter {

    private let filter: SCContentFilter
    private let configuration = SCStreamConfiguration()

    init(screen: NSScreen) async throws {
        let content = try await CaptureEngine.shareableContent()
        guard let displayID = CaptureEngine.displayID(of: screen),
              let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.noPermission
        }
        // 排除 QuickShot 自己的窗口（选区边框/工具栏等），否则边框线会
        // 被拍进每一帧，拼接后在长图里形成规律的分割线
        let exclusions = [CaptureEngine.ownApplication(in: content)].compactMap { $0 }
        filter = SCContentFilter(display: display,
                                 excludingApplications: exclusions,
                                 exceptingWindows: [])
        // 与屏幕物理像素一一对应，保证选区像素映射稳定
        configuration.width = Int(screen.frame.width * screen.backingScaleFactor)
        configuration.height = Int(screen.frame.height * screen.backingScaleFactor)
        // 长截图不包含鼠标指针：指针固定在屏幕同一位置，
        // 拍进去会在长图里反复出现（还会干扰帧匹配）
        configuration.showsCursor = false
    }

    /// 截取整屏（物理像素尺寸）
    func capture() async throws -> CGImage {
        try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}
