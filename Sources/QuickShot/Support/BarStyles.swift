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
        button.isBordered = false
        button.refusesFirstResponder = true
        button.toolTip = tooltip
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

    static func toolIcon(_ tool: AnnotationTool) -> NSImage {
        let fallbacks: [String]
        let text: String
        switch tool {
        case .select: fallbacks = ["hand.draw"]; text = "移动"
        case .arrow: fallbacks = ["arrow.up.forward"]; text = "箭头"
        case .rectangle: fallbacks = ["rectangle"]; text = "矩形"
        case .ellipse: fallbacks = ["oval", "circle"]; text = "椭圆"
        case .pen: fallbacks = ["pencil.tip"]; text = "画笔"
        case .text: fallbacks = ["character.textbox"]; text = "文字"
        case .counter: fallbacks = ["number"]; text = "序号"
        case .mosaic: fallbacks = ["grid", "circle.grid.cross"]; text = "马赛克"
        case .highlight: fallbacks = ["pencil.and.outline"]; text = "高亮"
        }
        return symbol(tool.symbolName, fallbacks: fallbacks, text: text)
    }

    /// 图标按钮（无边界，激活时高亮）
    static func iconButton(image: NSImage, tooltip: String) -> NSButton {
        let button = NSButton(image: image, target: nil, action: nil)
        button.isBordered = false
        button.refusesFirstResponder = true
        button.toolTip = tooltip
        button.imageScaling = .scaleProportionallyDown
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
