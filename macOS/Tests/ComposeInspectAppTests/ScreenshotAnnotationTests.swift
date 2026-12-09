import AppKit
import XCTest
@testable import ComposeInspectApp

final class ScreenshotAnnotationTests: XCTestCase {
    @MainActor func testExportUsesTopLeftPixelCoordinates() throws {
        let source = try XCTUnwrap(CGContext(data: nil, width: 60, height: 80, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        source.setFillColor(NSColor.white.cgColor)
        source.fill(CGRect(x: 0, y: 40, width: 60, height: 40))
        let annotation = ScreenshotAnnotation()
        annotation.image = source.makeImage()
        annotation.region = CGRect(x: 10, y: 5, width: 20, height: 16)
        annotation.note = "顶部按钮"
        let url = try annotation.writeExport(to: FileManager.default.temporaryDirectory)
        defer { try? FileManager.default.removeItem(at: url) }
        func read(_ name: String) throws -> NSBitmapImageRep {
            try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url.appendingPathComponent(name))))
        }
        let crop = try read("选区原图.png")
        XCTAssertEqual(crop.pixelsWide, 20)
        XCTAssertEqual(crop.pixelsHigh, 16)
        XCTAssertEqual(crop.colorAt(x: 5, y: 5)?.alphaComponent, 1)
        let full = try read("标注全图.png")
        XCTAssertEqual(full.pixelsHigh, 80)
        let border = try XCTUnwrap(full.colorAt(x: 10, y: 10)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(border.redComponent, border.greenComponent)
        let note = try String(contentsOf: url.appendingPathComponent("问题描述.txt"), encoding: .utf8)
        XCTAssertTrue(note.contains("x=10, y=5, w=20, h=16"))
        XCTAssertTrue(note.contains(annotation.note))
    }
}
