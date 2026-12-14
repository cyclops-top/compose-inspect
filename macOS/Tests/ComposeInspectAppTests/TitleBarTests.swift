import AppKit
import SwiftUI
import XCTest
@testable import ComposeInspectApp

final class TitleBarTests: XCTestCase {
    @MainActor
    func testToolbarPanelVisibilityKeepsPreviewMounted() {
        _ = NSApplication.shared
        let tools = ToolchainSettings()
        let controller = PersistedSplitController()
        controller.storageKey = UUID().uuidString
        defer { UserDefaults.standard.removeObject(forKey: controller.storageKey) }
        controller.flexiblePane = 1
        func configure(_ collapsed: Bool) {
            controller.configure(panes: [
                .init(minimum: 180, collapsed: collapsed) { Color.clear },
                .init(minimum: 260) { Color.clear },
                .init(minimum: 255, collapsed: collapsed) { Color.clear }
            ], tools: tools)
        }
        configure(false)
        let preview = controller.splitViewItems[1].viewController
        configure(true)
        XCTAssertEqual(controller.splitViewItems.map(\.isCollapsed), [true, false, true])
        configure(false)
        XCTAssertEqual(controller.splitViewItems.map(\.isCollapsed), [false, false, false])
        XCTAssertTrue(preview === controller.splitViewItems[1].viewController)
    }

    @MainActor
    func testDoubleClickFillsVisibleFrameThenRestoresOriginalFrame() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let window = NSWindow(contentRect: screen.visibleFrame.insetBy(dx: 120, dy: 100),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        window.title = "CompScope"
        let delegate = AppDelegate()
        let original = window.frame
        func click(y: CGFloat, count: Int) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
                location: NSPoint(x: window.frame.width / 2, y: y), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1))
            return delegate.handleTitleBarDoubleClick(event)
        }
        XCTAssertFalse(try click(y: 40, count: 2))
        XCTAssertFalse(try click(y: original.height - 10, count: 1))
        XCTAssertTrue(try click(y: original.height - 10, count: 2))
        XCTAssertEqual(window.frame, screen.visibleFrame)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        XCTAssertTrue(try click(y: window.frame.height - 10, count: 2))
        XCTAssertEqual(window.frame, original)
    }
}
