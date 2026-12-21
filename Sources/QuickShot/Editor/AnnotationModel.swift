import AppKit
import CoreGraphics

/// 标注工具
enum AnnotationTool: String, CaseIterable {
    case select      // 移动/删除
    case arrow       // 箭头
    case rectangle   // 矩形
    case ellipse     // 椭圆
    case pen         // 画笔
    case text        // 文字
    case counter     // 序号
    case mosaic      // 马赛克
    case highlight   // 高亮

    var symbolName: String {
        switch self {
        case .select: return "move"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .pen: return "scribble"
        case .text: return "textformat"
        case .counter: return "list.number"
        case .mosaic: return "circle.grid.hex"
        case .highlight: return "highlighter"
        }
    }
}

/// 单个标注（画布坐标：flipped，点单位）
struct Annotation: Identifiable {

    enum Kind {
        case arrow(from: CGPoint, to: CGPoint)
        case rectangle(rect: CGRect)
        case ellipse(rect: CGRect)
        case pen(points: [CGPoint])
        case text(string: String, anchor: CGPoint, fontSize: CGFloat)
        case counter(number: Int, anchor: CGPoint, fontSize: CGFloat)
        case mosaic(rect: CGRect)
        case highlight(rect: CGRect)
    }

    var id = UUID()
    var color: AnnotationColor
    var lineWidth: CGFloat
    var kind: Kind

    /// 包围盒（含线宽），用于命中测试
    func bounds() -> CGRect {
        let pad = lineWidth
        switch kind {
        case .arrow(let from, let to):
            return CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                           width: abs(to.x - from.x), height: abs(to.y - from.y))
                .insetBy(dx: -pad, dy: -pad)
        case .rectangle(let rect), .ellipse(let rect), .mosaic(let rect), .highlight(let rect):
            return rect.insetBy(dx: -pad, dy: -pad)
        case .pen(let points):
            guard let first = points.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in points {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                .insetBy(dx: -pad, dy: -pad)
        case .text(let string, let anchor, let fontSize):
            let size = AnnotationFactory.measureText(string, fontSize: fontSize)
            return CGRect(origin: anchor, size: size).insetBy(dx: -4, dy: -4)
        case .counter(_, let anchor, let fontSize):
            let d = fontSize * 1.8
            return CGRect(x: anchor.x - d / 2, y: anchor.y - d / 2, width: d, height: d)
        }
    }

    /// 平移
    func translated(by delta: CGSize) -> Annotation {
        var copy = self
        switch kind {
        case .arrow(let from, let to):
            copy.kind = .arrow(from: from.offset(delta), to: to.offset(delta))
        case .rectangle(let rect):
            copy.kind = .rectangle(rect: rect.offsetBy(delta: delta))
        case .ellipse(let rect):
            copy.kind = .ellipse(rect: rect.offsetBy(delta: delta))
        case .pen(let points):
            copy.kind = .pen(points: points.map { $0.offset(delta) })
        case .text(let string, let anchor, let fontSize):
            copy.kind = .text(string: string, anchor: anchor.offset(delta), fontSize: fontSize)
        case .counter(let number, let anchor, let fontSize):
            copy.kind = .counter(number: number, anchor: anchor.offset(delta), fontSize: fontSize)
        case .mosaic(let rect):
            copy.kind = .mosaic(rect: rect.offsetBy(delta: delta))
        case .highlight(let rect):
            copy.kind = .highlight(rect: rect.offsetBy(delta: delta))
        }
        return copy
    }
}

private extension CGPoint {
    func offset(_ delta: CGSize) -> CGPoint {
        CGPoint(x: x + delta.width, y: y + delta.height)
    }
}

private extension CGRect {
    func offsetBy(delta: CGSize) -> CGRect {
        CGRect(origin: CGPoint(x: origin.x + delta.width, y: origin.y + delta.height), size: size)
    }
}

/// Codable 友好的颜色
struct AnnotationColor: Equatable {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat
    var a: CGFloat = 1

    init(_ color: NSColor) {
        let c = color.usingColorSpace(.deviceRGB) ?? .black
        r = c.redComponent; g = c.greenComponent; b = c.blueComponent; a = c.alphaComponent
    }

    init(r: CGFloat, g: CGFloat, b: CGFloat) {
        self.r = r; self.g = g; self.b = b
    }

    var nsColor: NSColor {
        NSColor(calibratedRed: r, green: g, blue: b, alpha: a)
    }

    static let red = AnnotationColor(r: 1, g: 0.23, b: 0.19)
    static let orange = AnnotationColor(r: 1, g: 0.58, b: 0)
    static let yellow = AnnotationColor(r: 1, g: 0.8, b: 0)
    static let green = AnnotationColor(r: 0.19, g: 0.82, b: 0.35)
    static let blue = AnnotationColor(r: 0.04, g: 0.52, b: 1)
    static let purple = AnnotationColor(r: 0.69, g: 0.32, b: 0.87)
    static let black = AnnotationColor(r: 0, g: 0, b: 0)
    static let white = AnnotationColor(r: 1, g: 1, b: 1)

    static let palette: [AnnotationColor] = [.red, .orange, .yellow, .green, .blue, .purple, .black, .white]
}

enum AnnotationFactory {

    static func measureText(_ string: String, fontSize: CGFloat) -> CGSize {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: fontSize)
        ]
        return (string as NSString).size(withAttributes: attributes)
    }

    static func textAttributes(color: AnnotationColor, fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.boldSystemFont(ofSize: fontSize),
            .foregroundColor: color.nsColor
        ]
    }

    /// 根据工具构造标注
    static func make(tool: AnnotationTool, color: AnnotationColor, lineWidth: CGFloat,
                     from: CGPoint, to: CGPoint, text: String? = nil, number: Int? = nil) -> Annotation? {
        let rect = Geometry.normalized(CGRect(x: min(from.x, to.x), y: min(from.y, to.y),
                                               width: abs(to.x - from.x), height: abs(to.y - from.y)))
        switch tool {
        case .select:
            return nil
        case .arrow:
            guard hypot(to.x - from.x, to.y - from.y) > 6 else { return nil }
            return Annotation(color: color, lineWidth: lineWidth, kind: .arrow(from: from, to: to))
        case .rectangle:
            guard rect.width > 3, rect.height > 3 else { return nil }
            return Annotation(color: color, lineWidth: lineWidth, kind: .rectangle(rect: rect))
        case .ellipse:
            guard rect.width > 3, rect.height > 3 else { return nil }
            return Annotation(color: color, lineWidth: lineWidth, kind: .ellipse(rect: rect))
        case .pen:
            return nil // 画笔走点集逻辑
        case .text:
            guard let text, !text.isEmpty else { return nil }
            return Annotation(color: color, lineWidth: lineWidth,
                              kind: .text(string: text, anchor: from, fontSize: textFontSize(lineWidth: lineWidth)))
        case .counter:
            return Annotation(color: color, lineWidth: lineWidth,
                              kind: .counter(number: number ?? 1, anchor: from,
                                              fontSize: textFontSize(lineWidth: lineWidth)))
        case .mosaic:
            guard rect.width > 3, rect.height > 3 else { return nil }
            return Annotation(color: color, lineWidth: lineWidth, kind: .mosaic(rect: rect))
        case .highlight:
            guard rect.width > 3, rect.height > 3 else { return nil }
            return Annotation(color: color, lineWidth: lineWidth, kind: .highlight(rect: rect))
        }
    }

    static func textFontSize(lineWidth: CGFloat) -> CGFloat {
        switch lineWidth {
        case ..<3: return 14
        case ..<6: return 18
        default: return 24
        }
    }
}

/// 标注文档：数组 + 撤销/重做
final class AnnotationDocument {

    private(set) var annotations: [Annotation] = []
    private var undoStack: [[Annotation]] = []
    private var redoStack: [[Annotation]] = []

    var onDidChange: (() -> Void)?

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isEmpty: Bool { annotations.isEmpty }

    var nextCounter: Int {
        annotations.reduce(0) { current, annotation in
            if case .counter(let number, _, _) = annotation.kind { return Swift.max(current, number) }
            return current
        } + 1
    }

    private func snapshot() {
        undoStack.append(annotations)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func add(_ annotation: Annotation) {
        snapshot()
        annotations.append(annotation)
        onDidChange?()
    }

    func remove(id: UUID) {
        guard let index = annotations.firstIndex(where: { $0.id == id }) else { return }
        snapshot()
        annotations.remove(at: index)
        onDidChange?()
    }

    /// 拖动移动（整个拖动只入栈一次）
    func beginMove() {
        snapshot()
    }

    func applyMove(id: UUID, delta: CGSize) {
        guard let index = annotations.firstIndex(where: { $0.id == id }) else { return }
        annotations[index] = annotations[index].translated(by: delta)
        onDidChange?()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = previous
        onDidChange?()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
        onDidChange?()
    }
}
