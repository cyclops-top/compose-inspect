import AppKit
import XCTest
@testable import ComposeInspectApp

final class ScreenshotAnnotationTests: XCTestCase {
    func testLayoutHitPrefersVisibleChildAndClipsToScreen() throws {
        let json = """
        [{"layer":0,"content":[{"bounds":"[0,0][200,200]","children":[
          {"text":"按钮","bounds":"[12,15][120,90]"},
          {"hidden":true,"bounds":"[12,15][15,20]"}
        ]}]}]
        """
        let controls = try AnnotationControl.parse(Data(json.utf8), screen: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(controls.count, 2)
        let hit = try XCTUnwrap(controls.first { $0.bounds.contains(CGPoint(x: 13, y: 18)) })
        XCTAssertEqual(hit.label, "按钮")
        XCTAssertEqual(hit.bounds, CGRect(x: 12, y: 15, width: 88, height: 75))
    }

    @MainActor func testCopyUsesTopLeftPixelCoordinates() throws {
        let source = try XCTUnwrap(CGContext(data: nil, width: 60, height: 80, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        source.setFillColor(NSColor.white.cgColor)
        source.fill(CGRect(x: 0, y: 40, width: 60, height: 40))
        let annotation = ScreenshotAnnotation()
        annotation.image = source.makeImage()
        annotation.region = CGRect(x: 10, y: 5, width: 20, height: 16)
        annotation.note = "顶部按钮"
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try annotation.copy(to: board)
        let items = try XCTUnwrap(board.pasteboardItems)
        XCTAssertEqual(items.count, 3)
        func read(_ index: Int) throws -> NSBitmapImageRep {
            try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(items[index].data(forType: .png))))
        }
        let crop = try read(1)
        XCTAssertEqual(crop.pixelsWide, 20)
        XCTAssertEqual(crop.pixelsHigh, 16)
        XCTAssertEqual(crop.colorAt(x: 5, y: 5)?.alphaComponent, 1)
        let full = try read(0)
        XCTAssertEqual(full.pixelsHigh, 80)
        let border = try XCTUnwrap(full.colorAt(x: 10, y: 10)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(border.redComponent, border.greenComponent)
        let note = try XCTUnwrap(items[2].string(forType: .string))
        XCTAssertTrue(note.contains("x=10, y=5, w=20, h=16"))
        XCTAssertTrue(note.contains(annotation.note))
    }
}
