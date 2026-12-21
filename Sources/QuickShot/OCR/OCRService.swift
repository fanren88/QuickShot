import AppKit
import Vision

/// OCR 文字识别（Vision：中文 + 英文）
enum OCRService {

    /// 识别图片中的文字，按阅读顺序（上→下）拼接
    static func recognize(_ image: CGImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: image)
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
}

/// OCR 结果面板
@MainActor
final class OCRPanelController {

    static let shared = OCRPanelController()

    private var panel: NSPanel?

    func show(text: String) {
        panel?.orderOut(nil)

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 380),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered,
                            defer: false)
        panel.title = "OCR 识别结果"
        panel.level = .floating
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
        textView.string = text
        textView.textColor = .labelColor
        scroll.documentView = textView
        content.addSubview(scroll)

        let copyButton = BarStyles.actionButton(title: "复制全部", primary: true)
        copyButton.frame = NSRect(x: 16, y: 14, width: 120, height: 30)
        copyButton.onAction = { PasteboardService.copyText(text) }
        content.addSubview(copyButton)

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
}
