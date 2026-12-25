import AppKit
import CoreGraphics
import UniformTypeIdentifiers

/// 同步登记格式，后台预编码 PNG。只向原 item 提供数据，旧任务不会改写新剪贴板。
private final class ScreenshotProvider: NSObject, NSPasteboardItemDataProvider {
    private let queue = DispatchQueue(label: "com.azure.quickshot.encode", qos: .userInitiated)
    private var png: Data? // 只在 queue 内访问
    private let lock = NSLock()
    private var source: CGImage?

    init(image: CGImage) {
        source = image
        super.init()
        queue.async { [weak self] in
            guard let self else { return }
            self.png = PasteboardService.pngData(image)
            guard self.png != nil else { return }
            // 近期请求 TIFF 可直接用原图，避免长期持有裁剪图背后的整屏像素。
            self.queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.source = nil }
            }
        }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        // 系统要求同步答复。优先读取 TIFF 的应用无需等待 PNG 编码。
        let data: Data?
        switch type {
        case .png:
            data = queue.sync { png }
        case .tiff:
            if let image = lock.withLock({ source }) {
                data = NSBitmapImageRep(cgImage: image).tiffRepresentation
            } else {
                data = queue.sync { png }.flatMap { NSBitmapImageRep(data: $0)?.tiffRepresentation }
            }
        default:
            return
        }
        if let data { item.setData(data, forType: type) }
    }
}

/// 剪贴板
enum PasteboardService {
    @MainActor private static var imageChangeCount: Int?

    @MainActor @discardableResult
    static func copy(_ image: CGImage, to board: NSPasteboard = .general) -> Bool {
        let item = NSPasteboardItem()
        guard item.setDataProvider(ScreenshotProvider(image: image), forTypes: [.png, .tiff]) else {
            return false
        }
        board.clearContents()
        guard board.writeObjects([item]) else { return false }
        if board === NSPasteboard.general { imageChangeCount = board.changeCount }
        return true
    }

    /// 应用正常退出前兑现尚未读取的格式，退出后仍可粘贴。
    @MainActor static func finishPendingCopy() {
        let board = NSPasteboard.general
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            guard board.changeCount == imageChangeCount else { return }
            _ = board.data(forType: type)
        }
    }

    static func copyText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image)
            .representation(using: .png, properties: [:])
    }
}

/// 保存
enum SaveService {

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }()

    /// 弹出保存面板。attachedTo 传 nil 时以 runModal 运行。
    static func savePanel(for image: CGImage,
                          attachedTo window: NSWindow?,
                          completion: @escaping (Bool) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = L10n.text("截屏 ", "Screenshot ") + "\(dateFormatter.string(from: Date()))"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            let saved: Bool
            if response == .OK, let url = panel.url, let data = PasteboardService.pngData(image) {
                saved = (try? data.write(to: url)) != nil
            } else {
                saved = false
            }
            completion(saved)
        }

        if let window {
            panel.beginSheetModal(for: window) { response in
                finish(response)
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            finish(panel.runModal())
        }
    }

    /// 保存录屏视频：把临时文件移动到用户选择的位置；取消则删除临时文件
    static func saveMovie(from sourceURL: URL,
                          attachedTo window: NSWindow?,
                          completion: @escaping (Bool) -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = L10n.text("录屏 ", "Recording ") + "\(dateFormatter.string(from: Date())).mp4"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        let finish: (URL?) -> Void = { destination in
            var saved = false
            if let destination {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try? FileManager.default.removeItem(at: destination)
                }
                saved = (try? FileManager.default.moveItem(at: sourceURL, to: destination)) != nil
            }
            if !saved {
                try? FileManager.default.removeItem(at: sourceURL)
            }
            completion(saved)
        }

        if let window {
            panel.beginSheetModal(for: window) { response in
                finish(response == .OK ? panel.url : nil)
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            finish(panel.runModal() == .OK ? panel.url : nil)
        }
    }
}
