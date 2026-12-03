import Foundation
import SwiftProtobuf

/// Interpret the shallow Protobuf message directly as the lossless inspector model.
enum SnapshotProtobuf {
    static func decode(_ data: Data) throws -> [String: InspectorJSON] {
        guard data.count <= 32 * 1024 * 1024 else { throw malformed }
        let frame = try Compscope_Snapshot(serializedBytes: data)
        // The writer may finish closing up to 512 containers after its last value.
        guard frame.events.count <= 2_000_000 + 512, frame.references.count <= frame.events.count else { throw malformed }
        var eventIndex = 0
        var refIndex = 0
        var expandedBytes = 0
        var numbers = Set<UInt32>()

        func reference() throws -> (UInt32, String) {
            guard refIndex < frame.references.count else { throw malformed }
            let id = frame.references[refIndex]
            refIndex += 1
            guard Int(id) < frame.strings.count else { throw malformed }
            let text = frame.strings[Int(id)]
            expandedBytes += text.utf8.count
            guard expandedBytes <= 32 * 1024 * 1024 else { throw malformed }
            return (id, text)
        }

        func next() throws -> Compscope_Snapshot.Event {
            guard eventIndex < frame.events.count else { throw malformed }
            if eventIndex.isMultiple(of: 4096) { try Task.checkCancellation() }
            defer { eventIndex += 1 }
            return frame.events[eventIndex]
        }

        func read(_ event: Compscope_Snapshot.Event, depth: Int) throws -> InspectorJSON {
            guard depth < 512 else { throw malformed }
            switch event {
            case .null: return .null
            case .false: return .bool(false)
            case .true: return .bool(true)
            case .string: return .string(try reference().1)
            case .number:
                let (id, token) = try reference()
                if numbers.insert(id).inserted {
                    guard token.utf8.count <= 128, let first = token.utf8.first,
                          first == 45 || (48...57).contains(first),
                          try InspectorJSON.parse(Data(token.utf8)) == .number(token) else { throw malformed }
                }
                return .number(token)
            case .object:
                var object: [String: InspectorJSON] = [:]
                var field = try next()
                while field != .end {
                    guard field == .key else { throw malformed }
                    let key = try reference().1
                    object[key] = try read(next(), depth: depth + 1)
                    field = try next()
                }
                return .object(object)
            case .array:
                var array: [InspectorJSON] = []
                var item = try next()
                while item != .end {
                    array.append(try read(item, depth: depth + 1))
                    item = try next()
                }
                return .array(array)
            default: throw malformed
            }
        }

        guard let root = try read(next(), depth: 0).object, eventIndex == frame.events.count,
              refIndex == frame.references.count else { throw malformed }
        return root
    }

    private static var malformed: CommandFailure { .failed("SDK Protobuf 快照格式无效或超过大小限制。") }
}
