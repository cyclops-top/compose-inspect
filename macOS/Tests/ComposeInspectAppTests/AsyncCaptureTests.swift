import AppKit
import SwiftUI
import XCTest
@testable import ComposeInspectApp
@testable import ComposeInspectCore

@MainActor
final class AsyncCaptureTests: XCTestCase {
    private func capture() throws -> CapturedSnapshot {
        let metadata = CaptureMetadata(serial: "test", packageName: "com.example.app", startedAt: Date(),
            finishedAt: Date(), diagnostics: [], baselineJSON: Data())
        let snapshot = InspectorSnapshot.demo().withCaptureContext(deviceName: "test", metadata: metadata)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32)!
        bitmap.bitmapData?.initialize(repeating: 0, count: 4)
        return CapturedSnapshot(snapshot: snapshot, imageData: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])))
    }

    private func store() -> WorkspaceStore {
        _ = NSApplication.shared
        let store = WorkspaceStore()
        store.deviceSession.selectedSerial = "test"
        store.deviceSession.packageName = "com.example.app"
        return store
    }

    func testTapBudgetReservesTimeForFirstResultCheck() throws {
        let now = ContinuousClock.now
        XCTAssertThrowsError(try WorkspaceStore.tapTimeout(until: now - .seconds(1), now: now))
        XCTAssertThrowsError(try WorkspaceStore.tapTimeout(until: now + .seconds(6), now: now))
        XCTAssertEqual(try WorkspaceStore.tapTimeout(until: now + .seconds(7), now: now), 1)
        XCTAssertEqual(try WorkspaceStore.tapTimeout(until: now + .seconds(16), now: now), 3)
    }

    func testStopInterruptsForegroundLookupBeforeItChangesThePackage() async throws {
        let store = store()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let adb = directory.appendingPathComponent("adb")
        let marker = directory.appendingPathComponent("started")
        try """
        #!/bin/sh
        echo 'topResumedActivity=ActivityRecord u0 dev.stale/.Activity'
        touch "$MARKER"
        exec /bin/sleep 8
        """.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ToolchainSettings(defaults: defaults, environment: ["ADB": adb.path, "MARKER": marker.path])
        store.deviceSession.devices = ADBDevice.parse("test device model:Test")
        let capture = Task { await store.capture(settings: settings) }
        let deadline = ContinuousClock.now + .seconds(4)
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(store.deviceSession.resolvingCaptureTarget)
        let stopped = ContinuousClock.now
        store.stopCapture()
        await capture.value
        XCTAssertLessThan(stopped.duration(to: .now), .seconds(3))
        XCTAssertFalse(store.isCapturing)
        XCTAssertEqual(store.deviceSession.packageName, "com.example.app")
        XCTAssertNil(store.errorMessage)
    }

    func testCaptureForPreviousTargetCannotReplaceCurrentSession() async throws {
        let store = store()
        let original = try capture()
        try await store.applyCapture(original)
        store.deviceSession.selectedSerial = "other-device"
        try await store.applyCapture(capture(), requiringCurrentTarget: true)
        XCTAssertEqual(store.snapshot.id, original.snapshot.id)
        XCTAssertEqual(store.snapshotIndex.nodes, original.snapshot.nodes)
    }

    func testPreparedIndexesMatchSnapshotAndCancellationPreservesSession() async throws {
        let store = store()
        let captured = try capture()
        try await store.applyCapture(captured)
        XCTAssertEqual(store.snapshotIndex.nodes, captured.snapshot.nodes)
        XCTAssertEqual(store.presentationIndex.nodes,
            InspectorSnapshotIndex(captured.snapshot, hidingInternals: store.hideInternalNodes,
                onlyClickable: store.onlyClickableNodes, configuration: store.filterConfiguration).nodes)
        let replacement = try capture()
        let task = Task { try await store.applyCapture(replacement) }
        task.cancel()
        do { try await task.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        XCTAssertEqual(store.snapshot.id, captured.snapshot.id)
        XCTAssertEqual(store.snapshotIndex.nodes, captured.snapshot.nodes)
    }
    func testRapidFilterEditsPublishOnlyLatestRules() async throws {
        let store = store()
        try await store.applyCapture(capture())
        let revision = store.presentationRevision
        let original = store.filterConfiguration
        store.filterConfiguration.hideTextImplementation.toggle()
        store.filterConfiguration.hideLayoutImplementation.toggle()
        store.filterConfiguration = original
        await store.waitForFilterIndexes()
        XCTAssertEqual(store.presentationRevision, revision + 1)
        XCTAssertEqual(store.presentationIndex.nodes,
            InspectorSnapshotIndex(store.snapshot, hidingInternals: store.hideInternalNodes,
                onlyClickable: store.onlyClickableNodes, configuration: original).nodes)
    }

    func testPendingFilterCannotOverwriteNewCapture() async throws {
        let store = store()
        try await store.applyCapture(capture())
        let original = store.filterConfiguration
        defer { store.filterConfiguration = original }
        store.filterConfiguration.hideTextImplementation.toggle()
        let replacement = try capture()
        try await store.applyCapture(replacement)
        await store.waitForFilterIndexes()
        XCTAssertEqual(store.snapshot.id, replacement.snapshot.id)
        XCTAssertEqual(store.snapshotIndex.nodes, replacement.snapshot.nodes)
        XCTAssertEqual(store.presentationIndex.nodes,
            InspectorSnapshotIndex(replacement.snapshot, hidingInternals: store.hideInternalNodes,
                onlyClickable: store.onlyClickableNodes, configuration: store.filterConfiguration).nodes)
    }

    func testSearchReusesItemsAndRestoresChildren() async throws {
        let store = store()
        try await store.applyCapture(capture())
        let coordinator = NativeHierarchyView.Coordinator(store: store)
        let outline = NSOutlineView()
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.outline = outline
        coordinator.synchronize(store: store)
        let root = try XCTUnwrap(coordinator.outlineView(outline, child: 0, ofItem: nil) as? NativeHierarchyView.Item)
        let children = root.children
        store.search = "no-such-component-123456"
        coordinator.synchronize(store: store)
        XCTAssertEqual(coordinator.outlineView(outline, numberOfChildrenOfItem: nil), 0)
        store.search = ""
        coordinator.synchronize(store: store)
        let restored = try XCTUnwrap(coordinator.outlineView(outline, child: 0, ofItem: nil) as? NativeHierarchyView.Item)
        XCTAssertTrue(root === restored)
        XCTAssertEqual(restored.children.count, children.count)
        for (before, after) in zip(children, restored.children) { XCTAssertTrue(before === after) }
    }


    func testSmartTreeProjectionFocusAndHoverPreserveRealPath() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkspaceStore(filterDefaults: defaults)
        let bounds = CGRect(x: 0, y: 0, width: 80, height: 80)
        func node(_ id: String, _ name: String, label: String? = nil, children: [InspectorNode] = []) -> InspectorNode {
            InspectorNode(id: id, rawID: 1, name: name, label: label, bounds: bounds, children: children)
        }
        let leaf = node("leaf", "Text", label: "标题")
        var branch = node("label", "Box", label: "有标签", children: [leaf])
        for i in (1...32).reversed() {
            branch = node("box\(i)", "Box", children: [branch])
        }
        let root = node("root", "HomeScreen", children: [branch, node("other", "Other")])
        let snapshot = InspectorSnapshot(packageName: "test", deviceName: "test", pixelSize: bounds.size, roots: [root])
        try await store.applyCapture(CapturedSnapshot(snapshot: snapshot, imageData: try capture().imageData))
        store.searchesAllComponents = true
        let coordinator = NativeHierarchyView.Coordinator(store: store)
        let outline = NSOutlineView(frame: NSRect(x: 0, y: 0, width: 300, height: 350))
        let column = NSTableColumn(identifier: .init("node"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.dataSource = coordinator
        outline.delegate = coordinator
        coordinator.outline = outline
        func sync() { coordinator.synchronize(store: store) }
        func item(_ row: Int) throws -> NativeHierarchyView.Item {
            try XCTUnwrap(outline.item(atRow: row) as? NativeHierarchyView.Item)
        }
        store.select("leaf")
        sync()
        let path = store.path.map(\.id)
        let locator = store.currentText
        XCTAssertEqual(try item(1).foldedIDs.count, 32)
        XCTAssertEqual(try item(2).node.id, "label")
        XCTAssertEqual(try item(3).hierarchyDepth, 34)
        coordinator.hover(try item(2))
        XCTAssertEqual(store.treeHoverID, "label")
        XCTAssertEqual(store.selectedNodeID, "leaf")
        XCTAssertEqual(store.currentText, locator)
        coordinator.hover(nil)
        XCTAssertNil(store.treeHoverID)
        store.focusTree(on: "label")
        sync()
        XCTAssertEqual(try item(0).node.id, "label")
        XCTAssertEqual(try item(0).hierarchyDepth, 33)
        XCTAssertEqual(outline.numberOfRows, 2)
        store.select("leaf")
        XCTAssertEqual(store.path.map(\.id), path)
        XCTAssertEqual(store.currentText, locator)
        store.select("other")
        XCTAssertNil(store.treeFocusID)
        sync()
        store.select("box16")
        sync()
        XCTAssertEqual(try item(outline.selectedRow).node.id, "box16")
        XCTAssertFalse(try item(outline.selectedRow).folded)
        store.search = "标题"
        sync()
        XCTAssertEqual(try item(1).node.id, "box1")
        XCTAssertFalse(try item(1).folded)
        store.search = ""
        store.select("leaf")
        sync()
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        sync()
        XCTAssertFalse(try item(1).folded)
        XCTAssertEqual(store.selectedNodeID, "leaf")
        XCTAssertEqual(try item(outline.selectedRow).hierarchyDepth, 34)
        store.smartFolding = false
        sync()
        XCTAssertTrue(store.unfoldedNodeIDs.isEmpty)
        XCTAssertFalse(try item(1).folded)
    }

    func testDepthStaysAtRightEdgeWhenScrollingLongNames() async throws {
        let store = store()
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let leaf = InspectorNode(id: "child", rawID: 2, name: String(repeating: "LongName", count: 12), bounds: bounds)
        let root = InspectorNode(id: "root", rawID: 1, name: "Root", bounds: bounds, children: [leaf])
        let snapshot = InspectorSnapshot(packageName: "test", deviceName: "test", pixelSize: bounds.size, roots: [root])
        try await store.applyCapture(CapturedSnapshot(snapshot: snapshot, imageData: try capture().imageData))
        store.searchesAllComponents = true
        let host = NSHostingController(rootView: NativeHierarchyView(store: store))
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 280, height: 240))
        defer { window.orderOut(nil) }
        host.view.layoutSubtreeIfNeeded()
        func findOutline(_ view: NSView) -> NSOutlineView? {
            if let outline = view as? NSOutlineView { return outline }
            for child in view.subviews {
                if let found = findOutline(child) { return found }
            }
            return nil
        }
        let outline = try XCTUnwrap(findOutline(host.view))
        let scroll = try XCTUnwrap(outline.enclosingScrollView)
        func edge(_ row: Int) throws -> CGFloat {
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true))
            cell.layoutSubtreeIfNeeded()
            let depth = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == String(row) })
            return depth.convert(depth.bounds, to: scroll).maxX
        }
        let original = try edge(0)
        XCTAssertEqual(try edge(1), original, accuracy: 1)
        XCTAssertGreaterThan(original, scroll.contentSize.width - 32)
        scroll.contentView.scroll(to: CGPoint(x: 90, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertGreaterThan(scroll.contentView.bounds.minX, 0)
        XCTAssertEqual(try edge(0), original, accuracy: 1)
        XCTAssertEqual(try edge(1), original, accuracy: 1)
    }
}
