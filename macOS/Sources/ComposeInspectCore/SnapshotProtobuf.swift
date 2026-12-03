import Foundation
import SwiftProtobuf

/// Interpret the shallow Protobuf message directly as the lossless inspector model.
enum SnapshotProtobuf {
    static func decode(_ data: Data) throws -> [String: InspectorJSON] {
        guard data.count <= 32 * 1024 * 1024 else { throw malformed }
        let frame = try Compscope_Snapshot(serializedBytes: data)
        // The writer may finish closing open containers after its last value.
        guard frame.events.count <= 2_000_000 + InspectorJSONContainer.maxDepth, frame.references.count <= frame.events.count else { throw malformed }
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

        var stack: [InspectorJSONContainer] = []
        while true {
            let event = try next()
            var value: InspectorJSON
            if event == .end {
                guard let closed = stack.popLast(), closed.key == nil else { throw malformed }
                value = closed.value
            } else if let parent = stack.last, parent.isObject, parent.key == nil {
                guard event == .key else { throw malformed }
                parent.key = try reference().1
                continue
            } else {
                guard stack.count < InspectorJSONContainer.maxDepth else { throw malformed }
                switch event {
                case .object, .array:
                    stack.append(InspectorJSONContainer(isObject: event == .object))
                    continue
                case .null: value = .null
                case .false: value = .bool(false)
                case .true: value = .bool(true)
                case .string: value = .string(try reference().1)
                case .number:
                    let (id, token) = try reference()
                    if numbers.insert(id).inserted {
                        guard token.utf8.count <= 128, let first = token.utf8.first,
                              first == 45 || (48...57).contains(first),
                              try InspectorJSON.parse(Data(token.utf8)) == .number(token) else { throw malformed }
                    }
                    value = .number(token)
                default: throw malformed
                }
            }
            if let parent = stack.last {
                parent.append(value)
            } else {
                guard let root = value.object, eventIndex == frame.events.count,
                      refIndex == frame.references.count else { throw malformed }
                return root
            }
        }
    }

    private static var malformed: CommandFailure { .failed("SDK Protobuf 快照格式无效或超过大小限制。") }
}
