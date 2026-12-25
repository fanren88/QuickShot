import AppKit
import CoreImage

/// 标注绘制器：在 flipped 点坐标空间中绘制底图 + 标注。
/// 屏幕绘制与最终导出共用同一套绘制逻辑，保证所见即所得。
final class AnnotationPainter {

    let baseImage: CGImage
    /// 像素 / 点比例（导出时 = 原始分辨率）
    let scale: CGFloat

    private var mosaicCache: [String: CGImage] = [:]
    static let ciContext = CIContext()

    init(baseImage: CGImage, canvasWidth: CGFloat) {
        self.baseImage = baseImage
        self.scale = CGFloat(baseImage.width) / max(canvasWidth, 1)
    }

    // MARK: - 导出

    /// 把底图与标注合成为最终图片（像素尺寸 == 底图）
    static func render(baseImage: CGImage, annotations: [Annotation], canvasSize: CGSize) -> CGImage? {
        let px = baseImage.width
        let py = baseImage.height
        guard px > 0, py > 0 else { return nil }
        let scale = CGFloat(px) / max(canvasSize.width, 1)

        guard let ctx = CGContext(data: nil,
                                  width: px,
                                  height: py,
                                  bitsPerComponent: 8,
                                  bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        // 翻转：CG 默认左下原点，改为左上原点（像素）→ 再缩放到点坐标
        ctx.translateBy(x: 0, y: CGFloat(py))
        ctx.scaleBy(x: 1, y: -1)
        ctx.scaleBy(x: scale, y: scale)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }

        let painter = AnnotationPainter(baseImage: baseImage, canvasWidth: canvasSize.width)
        painter.drawAll(annotations: annotations, draft: nil, in: CGRect(origin: .zero, size: canvasSize))
        return ctx.makeImage()
    }
    // MARK: - 绘制

    func drawAll(annotations: [Annotation], draft: Annotation?, in bounds: CGRect) {
        let base = NSImage(cgImage: baseImage, size: bounds.size)
        base.draw(in: bounds)
        for annotation in annotations {
            draw(annotation)
        }
        if let draft {
            draw(draft)
        }
    }

    private func draw(_ annotation: Annotation) {
        switch annotation.kind {
        case .highlight(let rect):
            fillRect(rect, color: annotation.color, alpha: 0.35)
        case .solidMask(let rect):
            // 向外取整，避免边缘像素与底图混色。
            fillRect(rect.integral, color: annotation.color, alpha: 1)
        case .mosaic(let rect):
            drawMosaic(rect: rect, color: annotation.color)
        case .arrow(let from, let to):
            drawArrow(from: from, to: to, annotation: annotation)
        case .rectangle(let rect):
            strokeRect(rect, annotation: annotation)
        case .ellipse(let rect):
            strokeEllipse(rect, annotation: annotation)
        case .pen(let points):
            drawPen(points: points, annotation: annotation)
        case .text(let string, let anchor, let fontSize):
            NSAttributedString(string: string,
                                attributes: AnnotationFactory.textAttributes(color: annotation.color, fontSize: fontSize))
                .draw(at: anchor)
        case .counter(let number, let anchor, let fontSize):
            drawCounter(number: number, at: anchor, fontSize: fontSize, annotation: annotation)
        }
    }

    private func fillRect(_ rect: CGRect, color: AnnotationColor, alpha: CGFloat) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setFillColor(color.nsColor.withAlphaComponent(alpha).cgColor)
        ctx.fill(rect)
        ctx.restoreGState()
    }

    private func strokeRect(_ rect: CGRect, annotation: Annotation) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setStrokeColor(annotation.color.nsColor.cgColor)
        ctx.setLineWidth(annotation.lineWidth)
        ctx.stroke(rect)
        ctx.restoreGState()
    }

    private func strokeEllipse(_ rect: CGRect, annotation: Annotation) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setStrokeColor(annotation.color.nsColor.cgColor)
        ctx.setLineWidth(annotation.lineWidth)
        ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private func drawArrow(from: CGPoint, to: CGPoint, annotation: Annotation) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let width = annotation.lineWidth
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }
        let unit = CGPoint(x: dx / length, y: dy / length)
        let perpendicular = CGPoint(x: -unit.y, y: unit.x)
        let headLength = max(12, width * 3.2)
        let headWidth = headLength * 0.9

        ctx.saveGState()
        ctx.setStrokeColor(annotation.color.nsColor.cgColor)
        ctx.setFillColor(annotation.color.nsColor.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        // 箭身（到三角底部，避免穿出头尖）
        let lineEnd = CGPoint(x: to.x - unit.x * headLength * 0.55,
                              y: to.y - unit.y * headLength * 0.55)
        ctx.move(to: from)
        ctx.addLine(to: lineEnd)
        ctx.strokePath()
        // 箭头
        let baseCenter = CGPoint(x: to.x - unit.x * headLength, y: to.y - unit.y * headLength)
        ctx.move(to: to)
        ctx.addLine(to: CGPoint(x: baseCenter.x + perpendicular.x * headWidth / 2,
                                y: baseCenter.y + perpendicular.y * headWidth / 2))
        ctx.addLine(to: CGPoint(x: baseCenter.x - perpendicular.x * headWidth / 2,
                                y: baseCenter.y - perpendicular.y * headWidth / 2))
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func drawPen(points: [CGPoint], annotation: Annotation) {
        guard points.count > 1, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let path = CGMutablePath()
        path.move(to: points[0])
        if points.count == 2 {
            path.addLine(to: points[1])
        } else {
            for i in 1..<(points.count - 1) {
                let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2,
                                  y: (points[i].y + points[i + 1].y) / 2)
                path.addQuadCurve(to: mid, control: points[i])
            }
            path.addLine(to: points[points.count - 1])
        }
        ctx.saveGState()
        ctx.setStrokeColor(annotation.color.nsColor.cgColor)
        ctx.setLineWidth(annotation.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawCounter(number: Int, at anchor: CGPoint, fontSize: CGFloat, annotation: Annotation) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let diameter = fontSize * 1.8
        let frame = CGRect(x: anchor.x - diameter / 2, y: anchor.y - diameter / 2,
                           width: diameter, height: diameter)
        ctx.saveGState()
        ctx.setFillColor(annotation.color.nsColor.cgColor)
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2.5,
                      color: NSColor.black.withAlphaComponent(0.3).cgColor)
        ctx.fillEllipse(in: frame)
        ctx.restoreGState()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: fontSize * 0.8),
            .foregroundColor: NSColor.white
        ]
        let string = NSAttributedString(string: "\(number)", attributes: attributes)
        let size = string.size()
        string.draw(at: CGPoint(x: anchor.x - size.width / 2, y: anchor.y - size.height / 2))
    }

    private func drawMosaic(rect: CGRect, color: AnnotationColor) {
        // color 为空时直接画马赛克；否则画半透明色叠加 + 马赛克
        let image = mosaicCrop(for: rect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        if let image {
            NSImage(cgImage: image, size: rect.size).draw(in: rect)
        } else {
            ctx.setFillColor(NSColor(calibratedWhite: 0.75, alpha: 1).cgColor)
            ctx.fill(rect)
        }
        ctx.restoreGState()
    }

    /// 马赛克：裁剪底图区域 → CIPixellate → 缓存
    private func mosaicCrop(for rect: CGRect) -> CGImage? {
        let key = "\(rect.minX),\(rect.minY),\(rect.width),\(rect.height),\(scale)"
        if let cached = mosaicCache[key] { return cached }

        let pixelRect = CGRect(x: rect.minX * scale, y: rect.minY * scale,
                               width: rect.width * scale, height: rect.height * scale)
            .integral
        let bounds = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        let clamped = pixelRect.intersection(bounds)
        guard !clamped.isNull, clamped.width > 2, clamped.height > 2,
              let crop = baseImage.cropping(to: clamped) else { return nil }

        let result = Mosaic.pixelate(crop, cell: max(4, 8 * scale / 2))
        mosaicCache[key] = result
        return result
    }
}

/// 马赛克（像素化）
enum Mosaic {

    /// CoreImage 像素化
    static func pixelate(_ image: CGImage, cell: CGFloat) -> CGImage {
        guard let filter = CIFilter(name: "CIPixellate") else { return image }
        let ciImage = CIImage(cgImage: image)
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: 0, y: 0), forKey: "inputCenter")
        filter.setValue(cell, forKey: "inputScale")
        guard let output = filter.outputImage else { return image }
        let context = AnnotationPainter.ciContext
        return context.createCGImage(output, from: ciImage.extent) ?? image
    }
}
