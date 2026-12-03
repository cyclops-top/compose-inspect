package dev.composeinspect.payload

import dev.composeinspect.protocol.JsonFields
import java.io.ByteArrayOutputStream
import java.util.ArrayDeque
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
        visit(root)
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

    private inner class Cursor(private val container: Any) {
        private val names = (container as? JSONObject)?.keys()
        private var index = 0

        fun next(): Any? {
            when (container) {
                is JsonFields -> {
                    val keys = container.jsonKeys
                    while (index < keys.size) {
                        val field = index++
                        if (container.includeJsonField(field)) {
                            key(keys[field])
                            return container.jsonValue(field)
                        }
                    }
                }
                is JSONObject -> if (names!!.hasNext()) {
                    val name = names.next()
                    key(name)
                    return container.get(name)
                }
                is List<*> -> if (index < container.size) return container[index++]
                is JSONArray -> if (index < container.length()) return container.get(index++)
            }
            return exhausted
        }
    }

    private fun visit(root: JSONObject) {
        val stack = ArrayDeque<Cursor>()
        var value: Any? = root
        while (true) {
            require(stack.size < MAX_DEPTH) { "Snapshot exceeds nesting limit" }
            require(events.size() < MAX_EVENTS) { "Snapshot exceeds event limit" }
            when (value) {
                null, JSONObject.NULL -> events.write(NULL)
                is Boolean -> events.write(if (value) TRUE else FALSE)
                is String -> {
                    events.write(STRING)
                    references.varint(stringId(value))
                }
                is Number -> {
                    events.write(NUMBER)
                    val number = value
                    references.varint(numbers.getOrPut(number) { stringId(JSONObject.numberToString(number)) })
                }
                is JsonFields, is JSONObject, is List<*>, is JSONArray -> {
                    events.write(if (value is JsonFields || value is JSONObject) OBJECT else ARRAY)
                    stack.addLast(Cursor(value))
                }
                else -> error("Unsupported capture value: ${value.javaClass.name}")
            }
            while (true) {
                val cursor = stack.peekLast() ?: return
                value = cursor.next()
                if (value !== exhausted) break
                stack.removeLast()
                events.write(END)
            }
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
        val exhausted = Any()
        const val MAX_DEPTH = 2048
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
