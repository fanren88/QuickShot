import AppKit
import CoreGraphics

/// 坐标换算工具：AppKit 全局坐标(左下原点) / Quartz 全局坐标(左上原点) / 屏幕像素 三者互转
enum Geometry {

    /// Quartz 全局坐标 → AppKit 全局坐标（主屏为基准）
    static func appKitRect(fromQuartzRect rect: CGRect) -> CGRect {
        guard let mainFrame = NSScreen.screens.first?.frame else { return rect }
        // Quartz: y 向下，原点在主屏左上；AppKit: y 向上，原点在主屏左下
        let flippedY = mainFrame.maxY - rect.maxY
        return CGRect(x: rect.minX, y: flippedY, width: rect.width, height: rect.height)
    }

    /// AppKit 全局坐标 → Quartz 全局坐标
    static func quartzRect(fromAppKitRect rect: CGRect) -> CGRect {
        guard let mainFrame = NSScreen.screens.first?.frame else { return rect }
        let flippedY = mainFrame.maxY - rect.maxY
        return CGRect(x: rect.minX, y: flippedY, width: rect.width, height: rect.height)
    }

    /// AppKit 全局 rect → 指定屏幕的像素 rect（用于从冻结截图中裁剪）
    /// - Parameters:
    ///   - rect: AppKit 全局坐标下的选区
    ///   - frame: 屏幕 frame（AppKit 全局坐标，点单位）
    ///   - pixelSize: 冻结截图的像素尺寸
    static func pixelRect(forGlobalRect rect: CGRect, screenFrame frame: CGRect, pixelSize: CGSize) -> CGRect {
        let scaleX = pixelSize.width / frame.width
        let scaleY = pixelSize.height / frame.height
        let x = (rect.minX - frame.minX) * scaleX
        // 图片像素第 0 行对应屏幕顶部：AppKit maxY → 像素 y 0
        let y = (frame.maxY - rect.maxY) * scaleY
        let w = rect.width * scaleX
        let h = rect.height * scaleY
        return CGRect(x: x, y: y, width: w, height: h).integral
    }

    /// 标准化 rect（拖拽可能产生负宽高）
    static func normalized(_ rect: CGRect) -> CGRect {
        var r = rect
        if r.width < 0 { r.origin.x += r.width; r.size.width = -r.width }
        if r.height < 0 { r.origin.y += r.height; r.size.height = -r.height }
        return r
    }
}
