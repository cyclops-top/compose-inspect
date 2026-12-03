import Foundation
import XCTest
@testable import ComposeInspectCore

final class SnapshotProtobufTests: XCTestCase {
    private func frame(_ events: [Compscope_Snapshot.Event], _ refs: [UInt32], _ strings: [String]) throws -> Data {
        var message = Compscope_Snapshot()
        message.events = events
        message.references = refs
        message.strings = strings
        return try message.serializedData()
    }

    func testFullValueTypesAndLazyArchiveRetainExactNumbers() throws {
        let bytes = try frame([.object, .key, .array, .null, .false, .true, .string, .number, .object, .end, .end, .end],
                              [0, 0, 1], ["重复", "9223372036854775807"])
        let document = InspectorDocument(root: .object(try SnapshotProtobuf.decode(bytes)))
        XCTAssertEqual(document.root["重复"], .array([.null, .bool(false), .bool(true), .string("重复"), .number("9223372036854775807"), .object([:])]))
        let now = Date()
        let metadata = CaptureMetadata(serial: "s", packageName: "app", startedAt: now, finishedAt: now,
                                       diagnostics: [], document: document)
        let archived = try JSONEncoder().encode(metadata)
        XCTAssertEqual(try JSONDecoder().decode(CaptureMetadata.self, from: archived), metadata)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: archived) as? [String: Any])
        XCTAssertEqual(fields["baselineJSON"] as? String, document.originalJSON.base64EncodedString())
    }

    func testMalformedReferencesNumbersAndContainersFail() throws {
        for invalid in [
            try frame([.object, .key, .null, .end], [1], ["x"]),
            try frame([.object, .key, .number, .end], [0, 1], ["x", "1x"]),
            try frame([.object, .key, .array, .end], [0], ["x"]),
            try frame([.object, .end, .true], [], []),
            try frame([.object, .end], [0], ["unused"]),
        ] {
            XCTAssertThrowsError(try SnapshotProtobuf.decode(invalid))
        }
    }
}
