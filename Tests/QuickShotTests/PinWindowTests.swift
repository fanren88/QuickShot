import AppKit
import XCTest
@testable import QuickShot

final class PinWindowTests: XCTestCase {
    @MainActor
    func testCloseLeavesWindowLifetimeToARC() throws {
        _ = NSApplication.shared
        let context = try XCTUnwrap(CGContext(data: nil, width: 200, height: 100,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        weak var releasedWindow: PinWindow?
        autoreleasepool {
            let window = PinWindow(image: image, scale: 1)
            releasedWindow = window
            guard !window.isReleasedWhenClosed else {
                return XCTFail("AppKit must not release an ARC-managed pin on close")
            }
            window.pinToolbar.onClose?()
        }
        XCTAssertNil(releasedWindow)
    }
}
