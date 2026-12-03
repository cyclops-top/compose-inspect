package dev.composeinspect.collector

import org.jf.dexlib2.dexbacked.DexBackedDexFile
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.OutputStream
import java.io.InputStream
import java.util.zip.CRC32
import java.util.zip.CheckedInputStream
import java.util.zip.CheckedOutputStream
import java.util.zip.ZipFile
import kotlin.math.abs

/** Declaration keys use the compiler's sourceInfo file and base-36 package hash.
 * Call-site locations belong to the caller, especially for inlined functions.
 */
class ComposableReturns private constructor(internal val returning: Set<Declaration>,
                                           internal val forwarding: Set<Declaration> = emptySet()) {
    internal data class Declaration(val source: String, val name: String)

    internal fun returnsValue(name: String?, sourceInfo: String?): Boolean {
        if (name.isNullOrEmpty() || sourceInfo == null) return false
        val source = sourceInfo.substringAfterLast(':', "")
        return Declaration(source, name) in returning
    }

    internal fun forwardsSlot(name: String?, sourceInfo: String?) =
        name != null && sourceInfo != null && Declaration(sourceInfo.substringAfterLast(':', ""), name) in forwarding

    internal fun writeIndex(stream: OutputStream, key: String, sorted: Boolean = false) {
        val checksum = CRC32()
        val output = DataOutputStream(CheckedOutputStream(stream.buffered(), checksum))
        output.writeUTF(key)
        val groups = if (key == assetHeader) listOf(returning) else listOf(returning, forwarding)
        for (group in groups) {
            val entries = if (sorted) group.sortedWith(compareBy(Declaration::source, Declaration::name)) else group
            output.writeInt(entries.size)
            for (entry in entries) {
                output.writeUTF(entry.source)
                output.writeUTF(entry.name)
            }
        }
        output.writeLong(checksum.value)
        output.flush()
    }

    companion object {
        val empty = ComposableReturns(emptySet())
        private const val composer = "Landroidx/compose/runtime/Composer;"
        private val unitReturns = setOf("V", "Lkotlin/Unit;")
        private val dexEntry = Regex("""classes(?:[0-9]+)?\.dex""")

        // Bump the asset name and header when either declaration proof changes.
        internal const val completeAssetName = "composeinspect/declarations-v2"
        internal const val completeHeader = "CompScope-declarations-v2"
        internal const val assetName = "composeinspect/return-index-v1"
        internal const val assetHeader = "CompScope-returns-v1"

        internal fun readIndex(source: InputStream, key: String): ComposableReturns? {
            val checksum = CRC32()
            val input = DataInputStream(CheckedInputStream(source.buffered(), checksum))
            if (input.readUTF() != key) return null
            fun readEntries(): Set<Declaration> {
                val count = input.readInt()
                require(count in 0..200_000)
                return buildSet { repeat(count) { add(Declaration(input.readUTF(), input.readUTF())) } }
            }
            val entries = readEntries()
            val forwarding = if (key == assetHeader) emptySet() else readEntries()
            val calculated = checksum.value
            require(input.readLong() == calculated && input.read() == -1)
            return ComposableReturns(entries, forwarding)
        }

        fun fromApks(paths: List<String>): ComposableReturns = fromApks(paths, null)

        internal fun fromApks(paths: List<String>, bundled: ComposableReturns?): ComposableReturns {
            val builder = Builder(bundled)
            for (path in paths) ZipFile(path).use { apk ->
                for (entry in apk.entries()) {
                    if (!dexEntry.matches(entry.name)) continue
                    val bytes = ByteArray(Math.toIntExact(entry.size))
                    DataInputStream(apk.getInputStream(entry)).use { it.readFully(bytes) }
                    builder.addDex(bytes)
                }
            }
            return builder.finish()
        }
    }

    internal class Builder(private val bundled: ComposableReturns? = null) {
        private val slots = ForwardedSlots()
        private val values = mutableSetOf<Declaration>()
        private val veto = mutableSetOf<Declaration>()

        fun addDex(bytes: ByteArray) {
            val dex = DexBackedDexFile(null, bytes)
            val composerType = dex.typeSection.binarySearch(composer)
            if (composerType < 0) return
            // Decode method bodies only in classes with a candidate slot signature.
            val buffer = dex.buffer
            val signatures = IntArray(dex.protoSection.size)
            val hasSlot = BooleanArray(signatures.size)
            for (index in signatures.indices) {
                val proto = dex.protoSection.getOffset(index)
                val args = buffer.readSmallUint(proto + 8)
                if (args == 0) continue
                val count = buffer.readSmallUint(args)
                if ((0 until count).none { buffer.readUshort(args + 4 + it * 2) == composerType }) continue
                val descriptor = dex.protoSection[index]
                hasSlot[index] = "Lkotlin/jvm/functions/Function2;" in descriptor.parameterTypes
                signatures[index] = if (descriptor.returnType in unitReturns ||
                    "Lkotlin/coroutines/Continuation;" in descriptor.parameterTypes) -1 else 1
            }
            // Resolve source strings only for owners of Compose methods.
            val classIndices = IntArray(dex.typeSection.size) { -1 }
            for (index in dex.classSection.indices) {
                classIndices[buffer.readSmallUint(dex.classSection.getOffset(index))] = index
            }
            val sources = arrayOfNulls<String>(classIndices.size)
            val composeMethods = BooleanArray(dex.methodSection.size)
            val slotOwners = BooleanArray(sources.size)
            for (index in dex.methodSection.indices) {
                // DEX method_id_item: class_idx (ushort), proto_idx (ushort), name_idx.
                val offset = dex.methodSection.getOffset(index)
                val proto = buffer.readUshort(offset + 2)
                val category = signatures[proto]
                if (category == 0) continue
                val owner = buffer.readUshort(offset)
                val classIndex = classIndices[owner]
                if (classIndex < 0) continue
                val source = sources[owner] ?: run {
                    val type = dex.classSection[classIndex]
                    type.sourceFile?.let { file ->
                        val pkg = type.type.removePrefix("L").substringBeforeLast('/', "").replace('/', '.')
                        file + "#" + abs(pkg.hashCode()).toString(36)
                    }
                }?.also { sources[owner] = it } ?: continue
                composeMethods[index] = true
                if (hasSlot[proto] && category < 0) slotOwners[owner] = true
                val rawName = dex.methodSection[index].name
                val name = rawName.substringBefore('-').substringBefore('$')
                if (name.isEmpty()) continue
                val key = Declaration(source, name)
                if (!hasSlot[proto] && "\$lambda\$" !in rawName) slots.veto(key)
                if (bundled == null) {
                    if (category > 0) values.add(key) else veto.add(key)
                }
            }
            val targets = ForwardedSlots.InvokeTargets(dex)
            for (index in dex.classSection.indices) {
                val owner = buffer.readSmallUint(dex.classSection.getOffset(index))
                if (!slotOwners[owner]) continue
                val source = sources[owner] ?: continue
                for (method in dex.classSection[index].methods) {
                    if (composeMethods[method.methodIndex]) slots.inspect(method, source, targets)
                }
            }
        }

        fun finish(): ComposableReturns {
            // Source information may not distinguish overloads with the same name.
            values.removeAll(veto)
            return ComposableReturns(bundled?.returning ?: values, slots.resolve())
        }
    }
}
