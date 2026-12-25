import AppKit
import XCTest
@testable import QuickShot

final class PasteboardServiceTests: XCTestCase {
    private func image(width: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 24,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 24))
        return try XCTUnwrap(context.makeImage())
    }

    @MainActor func testImmediatePasteInEitherOrder() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let formats: [NSPasteboard.PasteboardType] = [.png, .tiff]
        for order in [formats, Array(formats.reversed())] {
            let source = try image(width: 43)
            XCTAssertTrue(PasteboardService.copy(source, to: board))
            for type in order {
                let data = try XCTUnwrap(board.data(forType: type))
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
                XCTAssertEqual(bitmap.pixelsWide, 43)
                XCTAssertEqual(bitmap.pixelsHigh, 24)
                let color = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
                XCTAssertEqual(color.redComponent, 1, accuracy: 0.01)
            }
        }
    }

    @MainActor func testNewerCopyWins() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = try image(width: 3840)
        let second = try image(width: 32)
        XCTAssertTrue(PasteboardService.copy(first, to: board))
        XCTAssertTrue(PasteboardService.copy(second, to: board))
        let data = try XCTUnwrap(board.data(forType: .png))
        XCTAssertEqual(NSBitmapImageRep(data: data)?.pixelsWide, 32)
        board.clearContents()
        board.setString("new", forType: .string)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(board.string(forType: .string), "new")
    }
}
