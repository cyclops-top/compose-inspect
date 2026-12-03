package dev.composeinspect.protocol.index

import java.io.DataInputStream
import java.io.InputStream
import java.util.zip.CRC32
import java.util.zip.CheckedInputStream

/** Versioned data shared across the host and signed collector class loaders. */
class PackagedIndexV2(val returning: Set<Declaration>, val forwarding: Set<Declaration>) {
    data class Declaration(val source: String, val name: String)
    fun interface Provider { fun await(): PackagedIndexV2? }

    companion object {
        const val ASSET = "composeinspect/declarations-v2"
        const val HEADER = "CompScope-declarations-v2"

        fun read(source: InputStream, key: String = HEADER, hasForwarding: Boolean = true): PackagedIndexV2? {
            val checksum = CRC32()
            val input = DataInputStream(CheckedInputStream(source.buffered(), checksum))
            if (input.readUTF() != key) return null
            fun entries(): Set<Declaration> {
                val count = input.readInt()
                require(count in 0..200_000)
                return buildSet { repeat(count) { add(Declaration(input.readUTF(), input.readUTF())) } }
            }
            val returning = entries()
            val forwarding = if (hasForwarding) entries() else emptySet()
            val calculated = checksum.value
            require(input.readLong() == calculated && input.read() == -1)
            return PackagedIndexV2(returning, forwarding)
        }
    }
}
