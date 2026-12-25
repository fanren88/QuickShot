import XCTest
@testable import QuickShot

final class PinResizeTests: XCTestCase {
    private let start = CGRect(x: -400, y: 100, width: 400, height: 200)

    func testCenterMovesAndRightEdgeResizesAroundLeftMidpoint() throws {
        XCTAssertNil(PinResize(point: CGPoint(x: 200, y: 100), size: start.size))
        let handle = try XCTUnwrap(PinResize(point: CGPoint(x: 398, y: 90), size: start.size))
        let result = handle.frame(from: start, delta: CGSize(width: -100, height: 45), naturalSize: start.size)
        XCTAssertEqual(result, CGRect(x: -400, y: 125, width: 300, height: 150))
    }

    func testCornerKeepsOppositeCornerAndClampsToOriginalImageScale() throws {
        let handle = try XCTUnwrap(PinResize(point: CGPoint(x: 5, y: 195), size: start.size))
        let natural = CGSize(width: 200, height: 100)
        let enlarged = handle.frame(from: start, delta: CGSize(width: -800, height: 400), naturalSize: natural)
        XCTAssertEqual(enlarged, CGRect(x: -800, y: 100, width: 800, height: 400))
        let shrunk = handle.frame(from: start, delta: CGSize(width: 600, height: -300), naturalSize: natural)
        XCTAssertEqual(shrunk, CGRect(x: -50, y: 100, width: 50, height: 25))
    }
}
