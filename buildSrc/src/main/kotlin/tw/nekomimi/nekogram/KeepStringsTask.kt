package tw.nekomimi.nekogram

import org.gradle.api.DefaultTask
import org.gradle.api.file.ConfigurableFileCollection
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.tasks.CacheableTask
import org.gradle.api.tasks.InputFiles
import org.gradle.api.tasks.OutputDirectory
import org.gradle.api.tasks.PathSensitive
import org.gradle.api.tasks.PathSensitivity
import org.gradle.api.tasks.TaskAction
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Writes res/raw/nagram_keep.xml, which tells the resource shrinker to keep every string of the fork.
 *
 * The settings look up their labels by name (the config key, see LocaleController.getAndroidResString). The
 * shrinker of Android Gradle Plugin 9.5 does not see such lookups and removes the strings from optimized
 * builds, so that the app shows "LOC_ERR:<key>" instead.
 */
@CacheableTask
abstract class KeepStringsTask : DefaultTask() {

    @get:InputFiles
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val strings: ConfigurableFileCollection

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @TaskAction
    fun generate() {
        val builder = DocumentBuilderFactory.newInstance().newDocumentBuilder()
        val names = strings.files.flatMap { file ->
            val nodes = builder.parse(file).getElementsByTagName("string")
            (0 until nodes.length).map { nodes.item(it).attributes.getNamedItem("name").nodeValue }
        }.distinct().sorted()
        check(names.isNotEmpty()) { "No strings found in ${strings.files}" }

        val raw = outputDir.get().dir("raw").asFile
        raw.mkdirs()
        raw.resolve("nagram_keep.xml").writeText(
            """
            |<?xml version="1.0" encoding="utf-8"?>
            |<resources xmlns:tools="http://schemas.android.com/tools"
            |    tools:keep="${names.joinToString(",") { "@string/$it" }}" />
            |""".trimMargin()
        )
    }
}
