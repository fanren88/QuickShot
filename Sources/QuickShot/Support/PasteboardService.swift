import AppKit
import CoreGraphics
import UniformTypeIdentifiers

/// 剪贴板
enum PasteboardService {

    /// 复制图片（TIFF + PNG 双格式）
    static func copy(_ image: CGImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        if let png = pngData(image) {
            pasteboard.setData(png, forType: .png)
        }
        let rep = NSBitmapImageRep(cgImage: image)
        if let tiff = rep.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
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
        panel.nameFieldStringValue = "截屏 \(dateFormatter.string(from: Date()))"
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
        panel.nameFieldStringValue = "录屏 \(dateFormatter.string(from: Date())).mp4"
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
