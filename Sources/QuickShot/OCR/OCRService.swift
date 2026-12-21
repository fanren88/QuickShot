import AppKit
import Vision

/// OCR 文字识别（Vision：中文 + 英文）
/// 面向截屏场景调优：fast 识别级别 + 降采样，优先低延迟；
/// 截图里的文字是屏幕渲染的清晰字形，不需要 accurate 模式的照片级处理。
enum OCRService {

    /// 识别前把图缩到此最长边以内（Retina 2x 对识别无增益，反而让耗时翻 4 倍）
    static let maxInputSide: CGFloat = 1600

    /// 识别图片中的文字，按阅读顺序（上→下）拼接
    static func recognize(_ image: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let signposter = Perf.signposter
            let state = signposter.beginInterval("ocr.recognize", id: signposter.makeSignpostID())
            defer { signposter.endInterval("ocr.recognize", state) }

            let input = downscaleIfNeeded(image)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false

            let handler = VNImageRequestHandler(cgImage: input)
            try handler.perform([request])

            guard let observations = request.results else { return "" }
            // Vision boundingBox 原点在左下，按 y 从大到小排序 = 从上到下阅读
            let sorted = observations.sorted { lhs, rhs in
                if abs(lhs.boundingBox.minY - rhs.boundingBox.minY) > 4 {
                    return lhs.boundingBox.minY > rhs.boundingBox.minY
                }
                return lhs.boundingBox.minX < rhs.boundingBox.minX
            }
            return sorted
                .map { $0.topCandidates(1).first?.string ?? "" }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }.value
    }

    /// 长边超过 maxInputSide 时按比例降采样（只缩不放）
    static func downscaleIfNeeded(_ image: CGImage) -> CGImage {
        let longest = max(image.width, image.height)
        let limit = Int(maxInputSide)
        guard longest > limit else { return image }
        let factor = CGFloat(limit) / CGFloat(longest)
        let width = max(1, Int(CGFloat(image.width) * factor))
        let height = max(1, Int(CGFloat(image.height) * factor))
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil,
                                   width: width,
                                   height: height,
                                   bitsPerComponent: 8,
                                   bytesPerRow: 0,
                                   space: space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage() ?? image
    }
}

/// OCR 结果面板（支持先显示「识别中…」再填充结果）
@MainActor
final class OCRPanelController {

    static let shared = OCRPanelController()

    private var panel: NSPanel?
    private var textView: NSTextView?
    private var copyButton: NSButton?
    private var currentText = ""

    /// 立即弹出「识别中…」面板（遮罩已关闭、屏幕已恢复实时）
    func showLoading() {
        panel?.orderOut(nil)
        panel = nil

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 380),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered,
                            defer: false)
        panel.title = "OCR 识别结果"
        // 高于编辑器(550)/贴图(600)，编辑器内点 OCR 也不会被盖住
        panel.level = NSWindow.Level(rawValue: 650)
        panel.hidesOnDeactivate = false

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 380))

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 56, width: 428, height: 308))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 428, height: 308))
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = NSFont.systemFont(ofSize: 13)
        textView.textColor = .secondaryLabelColor
        textView.string = "识别中…"
        scroll.documentView = textView
        content.addSubview(scroll)
        self.textView = textView

        let copyButton = BarStyles.actionButton(title: "复制全部", primary: true)
        copyButton.frame = NSRect(x: 16, y: 14, width: 120, height: 30)
        copyButton.isEnabled = false
        copyButton.onAction = { [weak self] in
            guard let text = self?.currentText, !text.isEmpty else { return }
            PasteboardService.copyText(text)
        }
        content.addSubview(copyButton)
        self.copyButton = copyButton

        panel.contentView = content

        if let mainScreen = NSScreen.main {
            let x = mainScreen.visibleFrame.midX - 230
            let y = mainScreen.visibleFrame.midY - 190
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    /// 识别完成后填充结果（面板已由 showLoading 弹出）
    func update(text: String) {
        currentText = text
        let display = text.isEmpty ? "（未识别到文字）" : text
        textView?.string = display
        textView?.textColor = text.isEmpty ? .secondaryLabelColor : .labelColor
        copyButton?.isEnabled = !text.isEmpty
    }

    /// 一步到位：弹面板 + 填充结果（识别已在外部完成时用）
    func show(text: String) {
        showLoading()
        update(text: text)
    }
}
