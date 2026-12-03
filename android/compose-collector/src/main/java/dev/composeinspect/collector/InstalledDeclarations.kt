package dev.composeinspect.collector

import android.content.Context
import android.util.AtomicFile
import android.util.Log
import dev.composeinspect.protocol.index.PackagedIndexV2
import java.io.File
import java.io.FileNotFoundException

/** Restore only an index for this exact installation and indexing algorithm. */
@JvmOverloads
fun ComposableReturns.Companion.fromInstalledApks(
    context: Context, paths: List<String>, preloaded: PackagedIndexV2.Provider? = null
): ComposableReturns {
    if (paths.size == 1) {
        try {
            val packaged = if (preloaded != null) preloaded.await()
                           else context.assets.open(completeAssetName).use { PackagedIndexV2.read(it) }
            if (packaged != null) return ComposableReturns(packaged)
        } catch (_: FileNotFoundException) {
            // Older plugins package only the return declarations.
        } catch (e: Exception) {
            Log.w("ComposeInspect", "Invalid packaged declaration index", e)
        }
    }
    val cache: AtomicFile
    val key: String
    try {
        cache = AtomicFile(File(context.codeCacheDir, "composeinspect-declarations-v3"))
        val updated = context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
        key = paths.joinToString(separator = "\u0000", prefix = "$updated\u0000") {
            val apk = File(it)
            "$it:${apk.length()}:${apk.lastModified()}"
        }
    } catch (e: Exception) {
        Log.w("ComposeInspect", "Index cache unavailable", e)
        return fromApks(paths)
    }
    try {
        val cached = cache.openRead().use { readIndex(it, key) }
        if (cached != null) return cached
    } catch (_: FileNotFoundException) {
        // First launch after installation or cache eviction.
    } catch (e: Exception) {
        Log.w("ComposeInspect", "Rebuilding unreadable return index", e)
    }
    // A base-only class index cannot establish coverage of code in other APKs.
    val bundled = if (paths.size == 1) {
        try {
            context.assets.open(assetName).use { readIndex(it, assetHeader) }
        } catch (_: FileNotFoundException) {
            null
        } catch (e: Exception) {
            Log.w("ComposeInspect", "Invalid packaged return index", e)
            null
        }
    } else null
    val index = fromApks(paths, bundled)
    try {
        val stream = cache.startWrite()
        try {
            index.writeIndex(stream, key)
            cache.finishWrite(stream)
        } catch (e: Exception) {
            cache.failWrite(stream)
            throw e
        }
    } catch (e: Exception) {
        Log.w("ComposeInspect", "Could not persist return index", e)
    }
    return index
}
