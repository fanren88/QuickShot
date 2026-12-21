import XCTest
@testable import QuickShot

final class GeometryTests: XCTestCase {

    func testNormalizedRect() {
        let rect = Geometry.normalized(CGRect(x: 100, y: 50, width: -80, height: -60))
        XCTAssertEqual(rect.origin.x, 20)
        XCTAssertEqual(rect.origin.y, -10)
        XCTAssertEqual(rect.width, 80)
        XCTAssertEqual(rect.height, 60)
    }

    func testPixelRectMapping() {
        // 屏幕 frame: (0, 0) ~ (1440, 900)（点），像素 2880×1800（2x）
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pixelSize = CGSize(width: 2880, height: 1800)
        // 选区：屏幕左上角 100×50 点
        let selection = CGRect(x: 0, y: 850, width: 100, height: 50)
        let pixel = Geometry.pixelRect(forGlobalRect: selection, screenFrame: frame, pixelSize: pixelSize)
        XCTAssertEqual(pixel.minX, 0)
        XCTAssertEqual(pixel.minY, 0)
        XCTAssertEqual(pixel.width, 200)
        XCTAssertEqual(pixel.height, 100)
    }
}
