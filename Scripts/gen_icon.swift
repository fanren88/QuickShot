// 生成 QuickShot 应用图标 PNG（运行方式：swift Scripts/gen_icon.swift 输出路径）
// 图标设计：圆角矩形底板（蓝紫渐变）+ 白色取景框 + 快门圆点

import AppKit
import CoreGraphics
import Foundation

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let side: CGFloat = 1024

let image = NSImage(size: NSSize(width: side, height: side))
image.lockFocus()

guard let ctx = NSGraphicsContext.current?.cgContext else {
    fatalError("no graphics context")
}

// 背景：圆角矩形（macOS 图标比例约 824/1024）
let inset: CGFloat = 92
let margin: CGFloat = 100
let radius: CGFloat = 185
let bodyRect = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)

// 渐变
let colors = [NSColor(calibratedRed: 0.16, green: 0.34, blue: 0.98, alpha: 1).cgColor,
              NSColor(calibratedRed: 0.55, green: 0.28, blue: 0.95, alpha: 1).cgColor] as CFArray
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!

ctx.saveGState()
let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
ctx.addPath(bodyPath)
ctx.clip()
ctx.drawLinearGradient(gradient,
                       start: CGPoint(x: 0, y: side),
                       end: CGPoint(x: side, y: 0),
                       options: [])
ctx.restoreGState()

// 白色取景框
let strokeInset: CGFloat = 150
let frameRect = bodyRect.insetBy(dx: margin + strokeInset * 0.35, dy: margin + strokeInset * 0.35)
ctx.saveGState()
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
ctx.setLineWidth(38)
ctx.setLineJoin(.round)
// 四角刻度式取景框
let cornerLength: CGFloat = 160
for (origin, dx, dy) in [
    (CGPoint(x: frameRect.minX, y: frameRect.minY), CGFloat(1), CGFloat(1)),
    (CGPoint(x: frameRect.maxX, y: frameRect.minY), CGFloat(-1), CGFloat(1)),
    (CGPoint(x: frameRect.minX, y: frameRect.maxY), CGFloat(1), CGFloat(-1)),
    (CGPoint(x: frameRect.maxX, y: frameRect.maxY), CGFloat(-1), CGFloat(-1))
] {
    ctx.move(to: origin)
    ctx.addLine(to: CGPoint(x: origin.x + dx * cornerLength, y: origin.y))
    ctx.move(to: origin)
    ctx.addLine(to: CGPoint(x: origin.x, y: origin.y + dy * cornerLength))
    ctx.strokePath()
}
ctx.restoreGState()

// 快门圆点（居中）
let shutterDiameter: CGFloat = 210
let shutterRect = CGRect(x: side / 2 - shutterDiameter / 2,
                         y: side / 2 - shutterDiameter / 2,
                         width: shutterDiameter,
                         height: shutterDiameter)
ctx.saveGState()
ctx.setFillColor(NSColor.white.cgColor)
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 30,
              color: NSColor.black.withAlphaComponent(0.25).cgColor)
ctx.fillEllipse(in: shutterRect)
ctx.restoreGState()

// 内部小圆（渐变蓝，呼应底板）
let innerDiameter: CGFloat = 120
let innerRect = CGRect(x: side / 2 - innerDiameter / 2,
                       y: side / 2 - innerDiameter / 2,
                       width: innerDiameter,
                       height: innerDiameter)
ctx.saveGState()
ctx.setFillColor(NSColor(calibratedRed: 0.16, green: 0.34, blue: 0.98, alpha: 1).cgColor)
ctx.fillEllipse(in: innerRect)
ctx.restoreGState()

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("PNG encoding failed")
}
try png.write(to: URL(fileURLWithPath: output))
print("icon written to \(output)")
