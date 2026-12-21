import AppKit

/// 内置中文色名表 + CIELab 最近色匹配
enum NamedColors {

    /// (中文名, hex)
    static let table: [(name: String, hex: UInt32)] = [
        ("赤红", 0xE60012), ("深红", 0x8B0000), ("朱红", 0xFF4C00), ("粉红", 0xFFB6C1),
        ("珊瑚色", 0xFF7F50), ("桃红", 0xFF69B4), ("橙色", 0xFFA500), ("琥珀色", 0xFFBF00),
        ("金黄色", 0xFFD700), ("柠檬黄", 0xFFF44F), ("米色", 0xF5F5DC), ("橄榄绿", 0x808000),
        ("草绿", 0x7CB342), ("翠绿", 0x2E9E5B), ("松绿", 0x00695C), ("薄荷绿", 0x98FF98),
        ("青色", 0x00FFFF), ("天蓝", 0x87CEEB), ("矢车菊蓝", 0x6495ED), ("钴蓝", 0x0047AB),
        ("藏蓝", 0x000080), ("紫罗兰", 0x8F00FF), ("紫色", 0x800080), ("洋红", 0xFF00FF),
        ("玫瑰红", 0xE0115F), ("棕色", 0x8B4513), ("咖啡色", 0x6F4E37), ("驼色", 0xC19A6B),
        ("灰色", 0x808080), ("银色", 0xC0C0C0), ("炭黑", 0x36454F), ("黑色", 0x000000),
        ("白色", 0xFFFFFF)
    ]

    /// 最近色名
    static func nearest(to color: NSColor) -> String {
        let lab = ColorSpace.rgbToLab(r: color.redComponent,
                                      g: color.greenComponent,
                                      b: color.blueComponent)
        var bestName = "未知色"
        var bestDistance = Double.greatestFiniteMagnitude
        for entry in table {
            let entryRGB = rgbComponents(hex: entry.hex)
            let entryLab = ColorSpace.rgbToLab(r: entryRGB.r, g: entryRGB.g, b: entryRGB.b)
            let distance = ColorSpace.labDistance(lab, entryLab)
            if distance < bestDistance {
                bestDistance = distance
                bestName = entry.name
            }
        }
        return bestName
    }

    /// 纯函数版（供单元测试）
    static func nearestName(r: CGFloat, g: CGFloat, b: CGFloat) -> String {
        let lab = ColorSpace.rgbToLab(r: r, g: g, b: b)
        return table.min(by: { lhs, rhs in
            let lhsRGB = rgbComponents(hex: lhs.hex)
            let rhsRGB = rgbComponents(hex: rhs.hex)
            let lhsLab = ColorSpace.rgbToLab(r: lhsRGB.r, g: lhsRGB.g, b: lhsRGB.b)
            let rhsLab = ColorSpace.rgbToLab(r: rhsRGB.r, g: rhsRGB.g, b: rhsRGB.b)
            return ColorSpace.labDistance(lab, lhsLab) < ColorSpace.labDistance(lab, rhsLab)
        })?.name ?? "未知色"
    }

    static func rgbComponents(hex: UInt32) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        (CGFloat((hex >> 16) & 0xFF) / 255,
         CGFloat((hex >> 8) & 0xFF) / 255,
         CGFloat(hex & 0xFF) / 255)
    }
}

/// 色彩空间换算（sRGB ↔ CIELab，D65 白点）
enum ColorSpace {

    /// sRGB (0-1) → CIELab
    static func rgbToLab(r: CGFloat, g: CGFloat, b: CGFloat) -> (l: Double, a: Double, b: Double) {
        let linearR = linearize(r)
        let linearG = linearize(g)
        let linearB = linearize(b)

        // sRGB → XYZ (D65)
        let x = linearR * 0.4124564 + linearG * 0.3575761 + linearB * 0.1804375
        let y = linearR * 0.2126729 + linearG * 0.7151522 + linearB * 0.0721750
        let z = linearR * 0.0193339 + linearG * 0.1191920 + linearB * 0.9503041

        // 归一化到 D65 白点
        let xn = 0.95047, yn = 1.00000, zn = 1.08883
        func f(_ t: Double) -> Double {
            let delta: Double = 6 / 29
            if t > delta * delta * delta {
                return cbrt(t)
            }
            return t / (3 * delta * delta) + 4 / 29
        }
        let fx = f(x / xn), fy = f(y / yn), fz = f(z / zn)

        let l = 116 * fy - 16
        let a = 500 * (fx - fy)
        let bb = 200 * (fy - fz)
        return (l, a, bb)
    }

    /// Lab 之间的欧氏距离（ΔE 简化版）
    static func labDistance(_ lhs: (l: Double, a: Double, b: Double),
                            _ rhs: (l: Double, a: Double, b: Double)) -> Double {
        let dl = lhs.l - rhs.l
        let da = lhs.a - rhs.a
        let db = lhs.b - rhs.b
        return (dl * dl + da * da + db * db).squareRoot()
    }

    private static func linearize(_ component: CGFloat) -> Double {
        let c = Double(component)
        if c <= 0.04045 {
            return c / 12.92
        }
        return pow((c + 0.055) / 1.055, 2.4)
    }
}
