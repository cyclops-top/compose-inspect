package dev.composeinspect.sdk

import dev.composeinspect.protocol.index.PackagedIndexV2
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit.SECONDS
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.*
import org.junit.Test

class StartupDeclarationsTest {
    @Test fun earlyAndLateCapturesShareTheStartupRead() {
        val reading = CountDownLatch(1)
        val release = CountDownLatch(1)
        val waiting = CountDownLatch(1)
        val reads = AtomicInteger()
        val expected = PackagedIndexV2(emptySet(), emptySet())
        val worker = Executors.newSingleThreadExecutor()
        try {
            val index = StartupDeclarations {
                reads.incrementAndGet()
                reading.countDown()
                check(release.await(5, SECONDS))
                expected
            }
            assertTrue(reading.await(5, SECONDS))
            val early = worker.submit<PackagedIndexV2?> {
                waiting.countDown()
                index.await()
            }
            assertTrue(waiting.await(5, SECONDS))
            assertFalse(early.isDone)
            release.countDown()
            assertSame(expected, early.get(5, SECONDS))
            assertSame(expected, index.await())
            assertEquals(1, reads.get())
        } finally {
            release.countDown()
            worker.shutdownNow()
        }
    }
}
