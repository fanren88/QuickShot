import AppKit
import XCTest
@testable import QuickShot

final class SolidMaskTests: XCTestCase {
    func testReverseDragAndMove() throws {
        let mask = try XCTUnwrap(AnnotationFactory.make(tool: .solidMask, color: .blue, lineWidth: 3,
            from: CGPoint(x: 20, y: 12), to: CGPoint(x: 4, y: 2)))
        let moved = mask.translated(by: CGSize(width: 1, height: 3))
        guard case .solidMask(let rect) = moved.kind else { return XCTFail("Expected solid mask") }
        XCTAssertEqual(rect, CGRect(x: 5, y: 5, width: 16, height: 10))
        XCTAssertEqual(moved.color, .blue)
    }

    func testExportCoversWhiteBackgroundAtDoubleScale() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let mask = Annotation(color: .black, lineWidth: 3,
            kind: .solidMask(rect: CGRect(x: 4.2, y: 4.2, width: 7.6, height: 7.6)))
        let image = try XCTUnwrap(AnnotationPainter.render(baseImage: XCTUnwrap(context.makeImage()),
            annotations: [mask], canvasSize: CGSize(width: 16, height: 16)))
        let bitmap = NSBitmapImageRep(cgImage: image)
        for (x, expected) in [(7, 1.0), (8, 0.0), (16, 0.0), (23, 0.0), (24, 1.0)] {
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: 16)?.usingColorSpace(.sRGB))
            XCTAssertEqual(color.redComponent, CGFloat(expected), accuracy: 0.01)
            XCTAssertEqual(color.alphaComponent, 1)
        }
    }
}
