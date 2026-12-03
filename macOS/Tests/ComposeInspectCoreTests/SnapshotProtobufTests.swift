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

    func testDeepSnapshotRoundTripsThroughWireAndJSON() throws {
        let depth = 600
        let events: [Compscope_Snapshot.Event] = [.object, .key] + Array(repeating: .array, count: depth) +
            [.true] + Array(repeating: .end, count: depth + 1)
        let bytes = try frame(events, [0], ["tree"])
        let json = "{\"tree\":" + String(repeating: "[", count: depth) + "true" + String(repeating: "]", count: depth) + "}"
        let document = InspectorDocument(root: .object(try SnapshotProtobuf.decode(bytes)))
        XCTAssertEqual(document.originalJSON, Data(json.utf8))
        XCTAssertEqual(try InspectorDocument(data: document.originalJSON).root.jsonString(), json)
        let tooDeep = Array(repeating: Compscope_Snapshot.Event.array, count: InspectorJSONContainer.maxDepth)
        XCTAssertThrowsError(try SnapshotProtobuf.decode(frame([.object, .key] + tooDeep + [.null, .end], [0], ["tree"])))
        XCTAssertThrowsError(try InspectorJSON.parse(Data((String(repeating: "[", count: tooDeep.count) +
            "null" + String(repeating: "]", count: tooDeep.count)).utf8)))
    }

    func testMalformedReferencesNumbersAndContainersFail() throws {
        for invalid in [
            try frame([.object, .key, .null, .end], [1], ["x"]),
            try frame([.object, .key, .number, .end], [0, 1], ["x", "1x"]),
            try frame([.object, .key, .array, .end], [0], ["x"]),
            try frame([.object, .key, .end], [0], ["missingValue"]),
            try frame([.object, .false, .end], [], []),
            try frame([.object, .end, .true], [], []),
            try frame([.object, .end], [0], ["unused"]),
        ] {
            XCTAssertThrowsError(try SnapshotProtobuf.decode(invalid))
        }
    }
}
