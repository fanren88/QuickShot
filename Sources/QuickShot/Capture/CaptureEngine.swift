import AppKit
import CoreGraphics
import ScreenCaptureKit

/// 单块屏幕的冻结截图
struct CapturedScreen {
    let screen: NSScreen
    let image: CGImage
    /// 当前屏幕上的可交互窗口（AppKit 全局坐标，按 z 序从前往后）
    let windowRects: [CGRect]
}

enum CaptureError: LocalizedError {
    case noPermission

    var errorDescription: String? {
        switch self {
        case .noPermission:
            return "QuickShot 需要「屏幕录制」权限才能截图。\n授权后请完全退出并重新打开 QuickShot。\n\n提示：如果开关已经打开，请先关闭再重新打开（应用更新后旧授权会失效）。"
        }
    }
}

enum CaptureEngine {

    /// 抓取所有屏幕的当前画面（冻结帧）
    static func captureDisplays() async throws -> [CapturedScreen] {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw CaptureError.noPermission
        }

        let windowRects = normalWindowRects()

        var results: [CapturedScreen] = []
        for screen in NSScreen.screens {
            guard let displayID = displayID(of: screen) else { continue }
            let rects = windowRects.filter { $0.intersects(screen.frame) }

            var image: CGImage?
            if #available(macOS 14.0, *) {
                image = try? await captureViaScreenCaptureKit(displayID: displayID, screen: screen)
            }
            if image == nil {
                image = captureViaCoreGraphics(displayID: displayID)
            }
            guard let image else { continue }
            results.append(CapturedScreen(screen: screen, image: image, windowRects: rects))
        }

        if results.isEmpty {
            throw CaptureError.noPermission
        }
        return results
    }

    // MARK: - 屏幕权限引导

    /// 弹出引导用户授权的提示框
    static func presentPermissionAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "需要屏幕录制权限"
        alert.informativeText = CaptureError.noPermission.errorDescription ?? ""
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }

    // MARK: - 私有实现

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(truncatingIfNeeded: number.uint32Value)
    }

    /// 现代路径：ScreenCaptureKit（macOS 14+）
    /// 必须显式按 Retina 物理分辨率（点 × backingScale）设置输出尺寸；
    /// 否则系统按逻辑分辨率出图，Retina 屏上会模糊且导出只有一半像素。
    @available(macOS 14.0, *)
    private static func captureViaScreenCaptureKit(displayID: CGDirectDisplayID,
                                                    screen: NSScreen) async throws -> CGImage? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            return nil
        }
        let filter = SCContentFilter(display: display,
                                     excludingApplications: [],
                                     exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        config.width = max(2, Int(screen.frame.width * scale))
        config.height = max(2, Int(screen.frame.height * scale))
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// 回退路径：CGDisplayCreateImage（macOS 15 起废弃，仍可用）
    @available(macOS, introduced: 10.0, deprecated: 15.0)
    private static func captureViaCoreGraphics(displayID: CGDirectDisplayID) -> CGImage? {
        CGDisplayCreateImage(displayID)
    }

    /// 收集当前普通层级窗口（供悬停高亮），排除自己
    private static func normalWindowRects() -> [CGRect] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let myPID = ProcessInfo.processInfo.processIdentifier
        var rects: [CGRect] = []
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? Int, ownerPID != myPID else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { continue }
            guard bounds.width > 20, bounds.height > 20 else { continue }
            rects.append(Geometry.appKitRect(fromQuartzRect: bounds))
        }
        return rects
    }
}
