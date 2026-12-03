package dev.composeinspect.sdk

import android.app.Application
import android.os.Process
import android.util.Log
import dev.composeinspect.protocol.index.PackagedIndexV2
import java.io.FileNotFoundException
import java.util.concurrent.FutureTask
import kotlin.concurrent.thread

internal class StartupDeclarations(load: () -> PackagedIndexV2?) : PackagedIndexV2.Provider {
    private val task = FutureTask(load).also { work ->
        thread(name = "ComposeInspect-index", isDaemon = true) { work.run() }
    }

    override fun await(): PackagedIndexV2? = task.get()

    companion object {
        fun forApp(app: Application): StartupDeclarations? {
            if (!app.applicationInfo.splitSourceDirs.isNullOrEmpty()) return null
            return StartupDeclarations {
                Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
                try {
                    app.assets.open(PackagedIndexV2.ASSET).use { PackagedIndexV2.read(it) }
                } catch (_: FileNotFoundException) {
                    null
                } catch (e: Exception) {
                    Log.w("ComposeInspect", "Could not preload packaged declarations", e)
                    null
                }
            }
        }
    }
}
