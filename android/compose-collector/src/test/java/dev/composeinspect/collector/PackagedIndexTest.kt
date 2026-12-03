package dev.composeinspect.collector

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import java.io.ByteArrayOutputStream
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.util.zip.ZipFile

class PackagedIndexTest {
    @Test fun packagedIndexMatchesFinalDex() {
        val apk = System.getenv("COMPOSEINSPECT_INDEX_APK")
        assumeTrue("Requires a plugin-enabled debug APK", !apk.isNullOrEmpty())
        val device = ComposableReturns.fromApks(listOf(apk!!))
        ZipFile(apk).use { zip ->
            fun read(name: String, header: String) =
                zip.getInputStream(zip.getEntry("assets/$name")).use { requireNotNull(ComposableReturns.readIndex(it, header)) }
            val complete = read(ComposableReturns.completeAssetName, ComposableReturns.completeHeader)
            val legacy = read(ComposableReturns.assetName, ComposableReturns.assetHeader)
            assertTrue(device.returning.isNotEmpty())
            assertEquals(device.returning, complete.returning)
            assertEquals(device.forwarding, complete.forwarding)
            assertEquals(device.returning, legacy.returning)
        }
        val source = "C:MainActivity.kt#" + kotlin.math.abs("dev.composeinspect.sample".hashCode()).toString(36)
        for (name in listOf("ProbeBoundary", "ConditionalSlot", "NestedSlot")) {
            assertTrue("Expected slot forwarding: $name", device.forwardsSlot(name, source))
        }
        for (name in listOf("NoLayoutWrapper", "ConditionalUi", "InlineWrapper", "ReplacedSlot")) {
            assertTrue("Must retain visual component: $name", !device.forwardsSlot(name, source))
        }
    }

    @Test fun invalidCompleteIndexIsRejected() {
        val header = ComposableReturns.completeHeader
        val bytes = ByteArrayOutputStream().also { ComposableReturns.empty.writeIndex(it, header) }.toByteArray()
        assertNull(ComposableReturns.readIndex(bytes.inputStream(), ComposableReturns.assetHeader))
        for (invalid in listOf(bytes.copyOf(bytes.size - 1), bytes + 0, bytes.clone().also {
            it[it.lastIndex] = (it.last().toInt() xor 1).toByte()
        })) {
            assertTrue(runCatching { ComposableReturns.readIndex(invalid.inputStream(), header) }.isFailure)
        }
    }
}
