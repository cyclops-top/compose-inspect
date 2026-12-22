import XCTest
@testable import ComposeInspectApp
@testable import ComposeInspectCore

@MainActor
final class DeviceSessionTests: XCTestCase {
    func testTrackerReceivesEmptyFrameWithoutNewlineBeforeExit() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: script) }
        try """
        #!/bin/sh
        [ "$1" = track-devices ] || exit 1
        printf '0009a\tdevice\n'
        sleep 0.3
        printf '0000'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var count = 0
        try await DeviceSession().trackDevices(tools: InspectorToolchain(adb: script, environment: [:])) {
            count += 1
        }
        XCTAssertGreaterThanOrEqual(count, 2)
    }

    func testDeviceChangesPreserveOnlineSelectionAndClearStalePackages() async {
        let session = DeviceSession()
        session.applyDevices(ADBDevice.parse("a unauthorized"))
        XCTAssertNil(session.selectedSerial)
        session.applyDevices(ADBDevice.parse("a device"))
        XCTAssertEqual(session.selectedSerial, "a")
        session.packages = ["app"]
        session.packageName = "app"
        session.applyDevices(ADBDevice.parse("b device\na device"))
        XCTAssertEqual(session.selectedSerial, "a")
        XCTAssertEqual(session.packageName, "app")
        session.applyDevices(ADBDevice.parse("a offline\nb device"))
        XCTAssertEqual(session.selectedSerial, "b")
        XCTAssertTrue(session.packages.isEmpty)
        XCTAssertTrue(session.packageName.isEmpty)
        session.applyDevices([])
        XCTAssertNil(session.selectedSerial)
        session.applyDevices(ADBDevice.parse("a device\nb device"))
        XCTAssertNil(session.selectedSerial)
    }

    func testExplicitForegroundRefreshSwitchesRepeatedly() async throws {
        let session = DeviceSession()
        session.selectedSerial = "device"
        session.packageName = "app.first"
        try await session.refreshPackages(selectForeground: true) { _ in
            (["app.first", "app.second"], "app.second")
        }
        XCTAssertEqual(session.packageName, "app.second")
        try await session.refreshPackages(selectForeground: true) { _ in
            (["app.first", "app.second"], "app.first")
        }
        XCTAssertEqual(session.packageName, "app.first")
    }

    func testOrdinaryRefreshPreservesManualOverlaySelectionButInitializesEmptyTarget() async throws {
        let session = DeviceSession()
        session.selectedSerial = "device"
        session.packageName = "app.overlay"
        try await session.refreshPackages { _ in (["app.main", "app.overlay"], "app.main") }
        XCTAssertEqual(session.packageName, "app.overlay")
        session.packageName = ""
        try await session.refreshPackages { _ in (["app.main", "app.overlay"], "app.main") }
        XCTAssertEqual(session.packageName, "app.main")
    }

    func testExplicitRefreshReportsMissingForegroundWithoutClearingSelection() async throws {
        let session = DeviceSession()
        session.selectedSerial = "device"
        session.packageName = "app.selected"
        do {
            try await session.refreshPackages(selectForeground: true) { _ in (["app.selected"], nil) }
            XCTFail("Expected missing foreground error")
        } catch CommandFailure.failed {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(session.packageName, "app.selected")
    }

    func testManualSelectionDuringRefreshWins() async throws {
        let session = DeviceSession()
        session.selectedSerial = "device"
        session.packageName = "app.first"
        try await session.refreshPackages(selectForeground: true) { _ in
            session.packageName = "app.overlay"
            return (["app.main", "app.overlay"], "app.main")
        }
        XCTAssertEqual(session.packageName, "app.overlay")
    }

    func testOlderRefreshCannotOverwriteNewerResult() async throws {
        let session = DeviceSession()
        session.selectedSerial = "device"
        session.packageName = "app.first"
        try await session.refreshPackages(selectForeground: true) { _ in
            try await session.refreshPackages(selectForeground: true) { _ in (["app.new"], "app.new") }
            return (["app.old"], "app.old")
        }
        XCTAssertEqual(session.packageName, "app.new")
        XCTAssertEqual(session.packages, ["app.new"])
    }

    func testDeviceRoundTripInvalidatesPendingRefresh() async throws {
        let session = DeviceSession()
        session.selectedSerial = "A"
        session.packageName = "app.selected"
        try await session.refreshPackages(selectForeground: true) { _ in
            session.selectedSerial = "B"
            session.selectedSerial = "A"
            return (["app.stale"], "app.stale")
        }
        XCTAssertEqual(session.packageName, "app.selected")
        XCTAssertTrue(session.packages.isEmpty)
    }
}
