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
            return L10n.text("QuickShot 需要「屏幕录制」权限才能截图。\n授权后请完全退出并重新打开 QuickShot。\n\n提示：如果开关已经打开，请先关闭再重新打开（应用更新后旧授权会失效）。", "QuickShot needs Screen Recording access to take screenshots.\nAfter granting access, quit and reopen QuickShot.\n\nIf access is already enabled, try turning it off and on again.")
        }
    }
}

enum CaptureEngine {

    // MARK: - ShareableContent 缓存（热键→选区延迟的主要来源，尽量只取一次）

    private static var contentCache: (content: SCShareableContent, at: Date)?
    private static let contentTTL: TimeInterval = 30

    /// 取 ShareableContent（带 30 秒缓存）。只用于拿 SCDisplay 列表，短暂的陈旧无害。
    static func shareableContent() async throws -> SCShareableContent {
        if let cache = contentCache, Date().timeIntervalSince(cache.at) < contentTTL {
            return cache.content
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        contentCache = (content, Date())
        return content
    }

    /// 找到 QuickShot 自身进程（采集时排除自身窗口用：边框/工具栏不入镜）
    static func ownApplication(in content: SCShareableContent) -> SCRunningApplication? {
        let pid = ProcessInfo.processInfo.processIdentifier
        return content.applications.first { $0.processID == pid }
            ?? content.applications.first { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
    }

    /// 启动预热：已授权时提前建立与捕获服务的连接，消除首次截图的冷启动延迟
    static func warmUp() {
        guard CGPreflightScreenCaptureAccess() else { return }
        Task.detached(priority: .utility) {
            _ = try? await shareableContent()
        }
    }

    /// 抓取所有屏幕的当前画面（冻结帧）：内容取一次 + 多屏并行抓取
    static func captureDisplays() async throws -> [CapturedScreen] {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw CaptureError.noPermission
        }

        let signposter = Perf.signposter
        let state = signposter.beginInterval("captureDisplays", id: signposter.makeSignpostID())
        defer { signposter.endInterval("captureDisplays", state) }

        let windowRects = normalWindowRects()
        let content = try await shareableContent()

        // 在调用线程收集每屏计划（避免任务里跨线程碰 NSScreen）
        struct DisplayPlan {
            let screen: NSScreen
            let displayID: CGDirectDisplayID
            let filter: SCContentFilter
            let config: SCStreamConfiguration
            let rects: [CGRect]
        }
        var plans: [DisplayPlan] = []
        for screen in NSScreen.screens {
            guard let displayID = displayID(of: screen),
                  let display = content.displays.first(where: { $0.displayID == displayID }) else { continue }
            let scale = screen.backingScaleFactor
            let config = SCStreamConfiguration()
            config.width = max(2, Int(screen.frame.width * scale))
            config.height = max(2, Int(screen.frame.height * scale))
            config.showsCursor = false
            plans.append(DisplayPlan(
                screen: screen,
                displayID: displayID,
                filter: SCContentFilter(display: display,
                                        excludingApplications: [],
                                        exceptingWindows: []),
                config: config,
                rects: windowRects.filter { $0.intersects(screen.frame) }))
        }

        // 各屏并行抓取
        var images: [CGImage?] = Array(repeating: nil, count: plans.count)
        await withTaskGroup(of: (Int, CGImage?).self) { group in
            for (index, plan) in plans.enumerated() {
                group.addTask {
                    if #available(macOS 14.0, *) {
                        let image = try? await SCScreenshotManager.captureImage(contentFilter: plan.filter,
                                                                                configuration: plan.config)
                        return (index, image)
                    }
                    return (index, nil)
                }
            }
            for await (index, image) in group {
                images[index] = image
            }
        }

        // 组装（保持原屏幕顺序）；失败的屏走 CGDisplayCreateImage 兜底（罕见）
        var results: [CapturedScreen] = []
        for (index, plan) in plans.enumerated() {
            let image = images[index] ?? captureViaCoreGraphics(displayID: plan.displayID)
            guard let image else { continue }
            results.append(CapturedScreen(screen: plan.screen, image: image, windowRects: plan.rects))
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
        alert.messageText = L10n.text("需要屏幕录制权限", "Screen Recording Access Required")
        alert.informativeText = CaptureError.noPermission.errorDescription ?? ""
        alert.addButton(withTitle: L10n.text("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: L10n.text("稍后", "Later"))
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
