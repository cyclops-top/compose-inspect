package dev.composeinspect.payload

import dev.composeinspect.protocol.JsonFields
import java.io.ByteArrayOutputStream
import org.json.JSONArray
import org.json.JSONObject

/** Writes snapshot.proto packed fields directly from detached collector values.
 * Keeping the writer in the signed payload avoids linking a Protobuf runtime from the host APK. */
internal class SnapshotProtobuf {
    private val message = ByteArrayOutputStream()
    private val events = ByteArrayOutputStream()
    private val references = ByteArrayOutputStream()
    private val strings = HashMap<String, Int>()
    private val numbers = HashMap<Number, Int>()

    fun encode(root: JSONObject): ByteArray {
        visit(root, 0)
        message.write(18) // field 2, packed Event
        message.varint(events.size())
        events.writeTo(message)
        message.write(26) // field 3, packed uint32
        message.varint(references.size())
        references.writeTo(message)
        return message.toByteArray()
    }

    private fun stringId(text: String): Int = strings.getOrPut(text) {
        require(text.length <= MAX_BYTES && strings.size < MAX_EVENTS) { "Snapshot string table exceeds limit" }
        val bytes = text.toByteArray(Charsets.UTF_8)
        require(message.size() + bytes.size <= MAX_BYTES) { "Snapshot string table exceeds limit" }
        message.write(10) // field 1, string
        message.varint(bytes.size)
        message.write(bytes)
        strings.size
    }

    private fun key(name: String) {
        events.write(KEY)
        references.varint(stringId(name))
    }

    private fun visit(value: Any?, depth: Int) {
        require(depth < 512 && events.size() < MAX_EVENTS) { "Snapshot exceeds traversal limit" }
        when {
            value == null || value === JSONObject.NULL -> events.write(NULL)
            value is Boolean -> events.write(if (value) TRUE else FALSE)
            value is String -> {
                events.write(STRING)
                references.varint(stringId(value))
            }
            value is Number -> {
                events.write(NUMBER)
                references.varint(numbers.getOrPut(value) { stringId(JSONObject.numberToString(value)) })
            }
            value is JsonFields -> {
                events.write(OBJECT)
                val keys = value.jsonKeys
                for (i in keys.indices) if (value.includeJsonField(i)) {
                    key(keys[i])
                    visit(value.jsonValue(i), depth + 1)
                }
                events.write(END)
            }
            value is JSONObject -> {
                events.write(OBJECT)
                for (name in value.keys()) {
                    key(name)
                    visit(value.get(name), depth + 1)
                }
                events.write(END)
            }
            value is List<*> -> {
                events.write(ARRAY)
                for (child in value) visit(child, depth + 1)
                events.write(END)
            }
            value is JSONArray -> {
                events.write(ARRAY)
                for (i in 0 until value.length()) visit(value.get(i), depth + 1)
                events.write(END)
            }
            else -> error("Unsupported capture value: ${value.javaClass.name}")
        }
    }

    private fun ByteArrayOutputStream.varint(value: Int) {
        var remaining = value
        while (remaining >= 128) {
            write((remaining and 127) or 128)
            remaining = remaining ushr 7
        }
        write(remaining)
    }

    private companion object {
        const val MAX_BYTES = 16 * 1024 * 1024
        const val MAX_EVENTS = 2_000_000
        const val NULL = 0
        const val FALSE = 1
        const val TRUE = 2
        const val STRING = 3
        const val NUMBER = 4
        const val OBJECT = 5
        const val ARRAY = 6
        const val END = 7
        const val KEY = 8
    }
}
