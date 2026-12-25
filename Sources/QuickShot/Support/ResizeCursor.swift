import AppKit

@MainActor
enum ResizeCursor {
    static let ascending = diagonalCursor(dx: 1, dy: 1)
    static let descending = diagonalCursor(dx: 1, dy: -1)

    /// 自绘对角双向箭头光标（AppKit 未公开对角 resize 光标）
    private static func diagonalCursor(dx: CGFloat, dy: CGFloat) -> NSCursor {
        let side: CGFloat = 16
        let image = NSImage(size: NSSize(width: side, height: side))
        image.lockFocus()

        let center = NSPoint(x: side / 2, y: side / 2)
        let halfLength: CGFloat = 5.5
        let length = hypot(dx, dy)
        let ux = dx / length, uy = dy / length
        let px = -uy, py = ux // 垂直向量
        let start = NSPoint(x: center.x - ux * halfLength, y: center.y - uy * halfLength)
        let end = NSPoint(x: center.x + ux * halfLength, y: center.y + uy * halfLength)

        NSColor.labelColor.setStroke()
        NSColor.labelColor.setFill()
        let line = NSBezierPath()
        line.move(to: start)
        line.line(to: end)
        line.lineWidth = 2
        line.lineCapStyle = .round
        line.stroke()

        for (tip, dxSign) in [(end, CGFloat(1)), (start, CGFloat(-1))] {
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: tip.x, y: tip.y))
            arrow.line(to: NSPoint(x: tip.x - dxSign * ux * 4 + px * 2,
                                    y: tip.y - dxSign * uy * 4 + py * 2))
            arrow.line(to: NSPoint(x: tip.x - dxSign * ux * 4 - px * 2,
                                    y: tip.y - dxSign * uy * 4 - py * 2))
            arrow.close()
            arrow.fill()
        }

        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: 8, y: 8))
    }
}
