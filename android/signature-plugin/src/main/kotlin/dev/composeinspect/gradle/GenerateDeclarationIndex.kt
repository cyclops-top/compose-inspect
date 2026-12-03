package dev.composeinspect.gradle

import dev.composeinspect.collector.ComposableReturns
import org.gradle.api.DefaultTask
import org.gradle.api.file.ConfigurableFileCollection
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.tasks.CacheableTask
import org.gradle.api.tasks.InputFiles
import org.gradle.api.tasks.OutputDirectory
import org.gradle.api.tasks.PathSensitive
import org.gradle.api.tasks.PathSensitivity
import org.gradle.api.tasks.TaskAction

@CacheableTask
abstract class GenerateDeclarationIndex : DefaultTask() {
    @get:InputFiles
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val dexFolders: ConfigurableFileCollection

    @get:OutputDirectory
    abstract val assets: DirectoryProperty

    @TaskAction
    fun generate() {
        val builder = ComposableReturns.Builder()
        // The packager supplies directories of loose DEX. Never emit a partial
        // index if a future AGP supplies a different representation.
        val roots = dexFolders.files
        if (roots.any { it.exists() && !it.isDirectory && it.extension != "dex" }) {
            for (name in listOf(ComposableReturns.assetName, ComposableReturns.completeAssetName)) {
                java.nio.file.Files.deleteIfExists(assets.file(name).get().asFile.toPath())
            }
            logger.info("Skipping declaration index for unsupported DEX packaging inputs")
            return
        }
        val dex = dexFolders.asFileTree.matching { it.include("**/*.dex") }
        require(!dex.isEmpty) { "Packaging supplied no DEX files for the declaration index" }
        dex.forEach { builder.addDex(it.readBytes()) }
        val index = builder.finish()
        for ((name, header) in listOf(
            ComposableReturns.assetName to ComposableReturns.assetHeader,
            ComposableReturns.completeAssetName to ComposableReturns.completeHeader
        )) {
            val file = assets.file(name).get().asFile
            file.parentFile.mkdirs()
            file.outputStream().use { index.writeIndex(it, header, sorted = true) }
        }
    }
}
