import CoreGraphics

/// AppKit 屏幕坐标。负值为左或下，正值为右或上，零表示该轴居中。
struct PinResize {
    let x: CGFloat
    let y: CGFloat

    init?(point: CGPoint, size: CGSize) {
        func direction(_ position: CGFloat, _ length: CGFloat, inset: CGFloat) -> CGFloat {
            let zone = min(inset, length / 3)
            if position < zone { return -1 }
            if position >= length - zone { return 1 }
            return 0
        }
        let cornerX = direction(point.x, size.width, inset: 12)
        let cornerY = direction(point.y, size.height, inset: 12)
        x = direction(point.x, size.width, inset: cornerY == 0 ? 7 : 12)
        y = direction(point.y, size.height, inset: cornerX == 0 ? 7 : 12)
        if x == 0 && y == 0 { return nil }
    }

    /// 将鼠标位移投影到拖动方向，固定对角或对边中点。
    func frame(from start: CGRect, delta: CGSize, naturalSize: CGSize) -> CGRect {
        let dx = x * start.width
        let dy = y * start.height
        let factor = 1 + (dx * delta.width + dy * delta.height) / (dx * dx + dy * dy)
        let scale = Self.clamp(factor * start.width / naturalSize.width)
        let width = naturalSize.width * scale
        let height = naturalSize.height * scale
        return CGRect(x: start.minX + (start.width - width) * (1 - x) / 2,
                      y: start.minY + (start.height - height) * (1 - y) / 2,
                      width: width, height: height)
    }

    static func clamp(_ scale: CGFloat) -> CGFloat { min(max(scale, 0.25), 4) }
}
