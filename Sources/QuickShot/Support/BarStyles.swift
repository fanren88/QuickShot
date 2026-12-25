import AppKit

/// 共享 UI 样式（编辑器 / 贴图工具条）
enum BarStyles {

    /// 文字按钮（深色圆角风格）
    static func actionButton(title: String, primary: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.bezelStyle = .rounded
        button.refusesFirstResponder = true
        button.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        layerBackground(for: button, primary: primary)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: style
        ])
        return button
    }

    static func layerBackground(for button: NSButton, primary: Bool) {
        let color: NSColor = primary ? NSColor.controlAccentColor : NSColor(white: 0.22, alpha: 0.85)
        button.layer?.backgroundColor = color.cgColor
    }

    /// 更新按钮文字（保持深色风格），用于状态切换后重写标题
    static func applyTitle(to button: NSButton, text: String, primary: Bool) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        button.attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: style
        ])
        layerBackground(for: button, primary: primary)
    }

    /// 符号图标缓存（SF Symbol 首次加载有开销，编辑器每次打开都用到）
    private static var symbolCache: [String: NSImage] = [:]

    /// 符号图标，带备用与最终文字兜底；pointSize 指定时应用首选配置
    static func symbol(_ name: String, fallbacks: [String] = [], text: String? = nil,
                       pointSize: CGFloat? = nil) -> NSImage {
        let key = pointSize.map { "\(name)@\(Int($0))" } ?? name
        if let cached = symbolCache[key] { return cached }
        var image = resolveSymbol(name, fallbacks: fallbacks, text: text)
        if let pointSize {
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            image = image.withSymbolConfiguration(config) ?? image
        }
        symbolCache[key] = image
        return image
    }

    /// 动作图标按钮（编辑器动作栏用：深色底/强调底 + 白色图标，无文字）
    static func iconActionButton(symbolName: String, fallbacks: [String] = [],
                                 text: String, tooltip: String, primary: Bool) -> NSButton {
        let button = NSButton(image: symbol(symbolName, fallbacks: fallbacks, text: text, pointSize: 13),
                              target: nil, action: nil)
        prepareIconButton(button, tooltip: tooltip)
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = .white
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.layer?.backgroundColor = (primary ? NSColor.controlAccentColor
                                                 : NSColor(white: 0.30, alpha: 0.9)).cgColor
        button.widthAnchor.constraint(equalToConstant: 34).isActive = true
        button.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return button
    }

    /// NSButton 默认标题是 Button，中文系统会显示成「按钮」。图标按钮必须清掉标题。
    static func prepareIconButton(_ button: NSButton, tooltip: String) {
        button.title = ""
        button.alternateTitle = ""
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.refusesFirstResponder = true
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
    }

    private static func resolveSymbol(_ name: String, fallbacks: [String], text: String?) -> NSImage {
        if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
            return image
        }
        for fallback in fallbacks {
            if let image = NSImage(systemSymbolName: fallback, accessibilityDescription: nil) {
                return image
            }
        }
        let size = NSSize(width: 28, height: 18)
        let image = NSImage(size: size)
        image.lockFocus()
        (text ?? name) .draw(in: NSRect(origin: .zero, size: size), withAttributes: [
            .font: NSFont.systemFont(ofSize: 10),
            .foregroundColor: NSColor.labelColor
        ])
        image.unlockFocus()
        return image
    }

    /// 非模板图像，保留像素明暗和遮挡色。双层描边让黑白色在浅深背景上都可见。
    static func maskIcon(_ tool: AnnotationTool, color: AnnotationColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 20))
        image.lockFocus()
        let rect = NSRect(x: 2, y: 2, width: 16, height: 16)
        let outline = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        if tool == .solidMask {
            color.nsColor.setFill()
            rect.fill()
        } else {
            let shades: [CGFloat] = [0.32, 0.92, 0.57, 0.76,
                                     0.74, 0.46, 0.89, 0.22,
                                     0.94, 0.24, 0.65, 0.83,
                                     0.52, 0.79, 0.35, 0.57]
            for (index, shade) in shades.enumerated() {
                NSColor(white: shade, alpha: 1).setFill()
                NSRect(x: 2 + (index % 4) * 4, y: 2 + (index / 4) * 4, width: 4, height: 4).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.4).setStroke()
        outline.lineWidth = 2
        outline.stroke()
        NSColor.white.withAlphaComponent(0.8).setStroke()
        outline.lineWidth = 1
        outline.stroke()
        image.unlockFocus()
        return image
    }

    static func toolIcon(_ tool: AnnotationTool) -> NSImage {
        switch tool {
        case .select: return symbol("arrow.up.and.down.and.arrow.left.and.right", fallbacks: ["hand.draw", "arrow.up.and.down.and.arrow.left.and.right"], text: L10n.text("移动", "Move"))
        case .arrow: return symbol("arrow.up.right", fallbacks: ["arrow.up.forward"], text: L10n.text("箭头", "Arrow"))
        case .rectangle: return symbol("rectangle", fallbacks: ["rectangle"], text: L10n.text("矩形", "Rectangle"))
        case .ellipse: return symbol("circle", fallbacks: ["oval", "circle"], text: L10n.text("椭圆", "Ellipse"))
        case .pen: return symbol("scribble", fallbacks: ["pencil.tip"], text: L10n.text("画笔", "Pen"))
        case .text: return textToolIcon
        case .counter: return symbol("list.number", fallbacks: ["number"], text: L10n.text("序号", "Number"))
        case .mosaic: return symbol("circle.grid.hex", fallbacks: ["grid", "circle.grid.cross"], text: L10n.text("马赛克", "Mosaic"))
        case .solidMask: return symbol("square.fill", fallbacks: ["rectangle.fill"], text: L10n.text("遮挡", "Mask"))
        case .highlight: return symbol("highlighter", fallbacks: ["pencil.and.outline"], text: L10n.text("高亮", "Highlight"))
        }
    }

    // 固定的 T 形模板，避免系统根据语言替换文字标注图标。
    private static let textToolIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let path = NSBezierPath()
            path.lineWidth = 2
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            path.move(to: NSPoint(x: 3, y: 13))
            path.line(to: NSPoint(x: 3, y: 15))
            path.line(to: NSPoint(x: 15, y: 15))
            path.line(to: NSPoint(x: 15, y: 13))
            path.move(to: NSPoint(x: 9, y: 15))
            path.line(to: NSPoint(x: 9, y: 3))
            path.move(to: NSPoint(x: 6.5, y: 3))
            path.line(to: NSPoint(x: 11.5, y: 3))
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()

    /// Snipaste 式线宽图标：一条横线，粗细对应当前档位
    static func strokeWidthIcon(lineWidth: CGFloat) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.black.setStroke()
        let path = NSBezierPath()
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        let inset = max(2.5, lineWidth / 2)
        path.move(to: NSPoint(x: inset, y: 9))
        path.line(to: NSPoint(x: size.width - inset, y: 9))
        path.stroke()
        image.unlockFocus()
        image.isTemplate = true
        return image
    }

    /// 图标按钮（无边界、无文字，激活时高亮）
    static func iconButton(image: NSImage, tooltip: String) -> NSButton {
        let button = NSButton(image: image, target: nil, action: nil)
        prepareIconButton(button, tooltip: tooltip)
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = .labelColor
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    /// Snipaste 式当前颜色圆点：只有色块，不显示默认「按钮」标题
    static func colorDotButton(color: NSColor, tooltip: String) -> NSButton {
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        prepareIconButton(button, tooltip: tooltip)
        button.imagePosition = .noImage
        button.wantsLayer = true
        button.layer?.cornerRadius = 11
        button.layer?.borderWidth = 1.5
        button.layer?.borderColor = NSColor.white.withAlphaComponent(0.7).cgColor
        button.layer?.backgroundColor = color.cgColor
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return button
    }

    /// 垂直分隔线
    static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    /// 浮动工具条容器（毛玻璃）
    static func chipContainer(width: CGFloat, height: CGFloat) -> NSVisualEffectView {
        let view = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.material = .hudWindow
        view.blendingMode = .withinWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 10
        view.layer?.masksToBounds = true
        return view
    }
}

/// 颜色圆点按钮
final class SwatchButton: NSButton {

    let annotationColor: AnnotationColor
    private let diameter: CGFloat = 18

    init(annotationColor: AnnotationColor, target: Any?, action: Selector) {
        self.annotationColor = annotationColor
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        title = ""
        alternateTitle = ""
        imagePosition = .noImage
        wantsLayer = true
        layer?.backgroundColor = annotationColor.nsColor.cgColor
        layer?.cornerRadius = diameter / 2
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        isBordered = false
        refusesFirstResponder = true
        self.target = target as? AnyObject
        self.action = action
        toolTip = annotationColor.nsColor.htmlHexString
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    func setSelected(_ selected: Bool) {
        // 深色调色板底上：选中 = 白色粗描边；未选中 = 半透明白细描边
        layer?.borderWidth = selected ? 2.5 : 1
        layer?.borderColor = selected
            ? NSColor.white.cgColor
            : NSColor.white.withAlphaComponent(0.35).cgColor
    }
}

private extension NSColor {
    /// 用于 tooltip 的简易 HEX
    var htmlHexString: String {
        let c = usingColorSpace(.deviceRGB) ?? self
        return String(format: "#%02X%02X%02X",
                      Int(round(c.redComponent * 255)),
                      Int(round(c.greenComponent * 255)),
                      Int(round(c.blueComponent * 255)))
    }
}
