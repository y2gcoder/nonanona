package app.nonanona

import app.nonanona.feature.receiptimport.ItemTranslationAvailability
import app.nonanona.feature.receiptimport.ItemTranslationModels
import app.nonanona.feature.receiptimport.ItemTranslationModelsMissing
import app.nonanona.feature.receiptimport.MlKitItemTranslator
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.nl.translate.TranslateLanguage
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

class ItemTranslationTest {
    @Test
    fun checkingAndTranslatingWithoutBothModelsNeverRequestADownload() =
        runBlocking {
            val models = Models()
            val translator = MlKitItemTranslator(models)
            models.installed += TranslateLanguage.JAPANESE

            assertEquals(ItemTranslationAvailability.NeedsDownload, translator.availability())
            assertTrue(runCatching { translator.translate(listOf("緑茶")) }.exceptionOrNull() is ItemTranslationModelsMissing)
            assertTrue(models.downloads.isEmpty())
            assertTrue(models.translations.isEmpty())
        }

    @Test
    fun downloadRequiresWifiAndRetriesOnlyMissingModels() =
        runBlocking {
            val models = Models().apply { failLanguage = TranslateLanguage.KOREAN }
            val translator = MlKitItemTranslator(models)

            assertTrue(runCatching { translator.downloadModels() }.exceptionOrNull() is IOException)
            assertEquals(setOf(TranslateLanguage.JAPANESE), models.installed)
            assertEquals(ItemTranslationAvailability.NeedsDownload, translator.availability())
            models.failLanguage = null
            translator.downloadModels()

            assertEquals(
                listOf(TranslateLanguage.JAPANESE, TranslateLanguage.KOREAN, TranslateLanguage.KOREAN),
                models.downloads.map { it.first },
            )
            assertTrue(models.downloads.all { it.second.isWifiRequired })
            assertEquals(ItemTranslationAvailability.Ready, translator.availability())
            assertEquals(listOf("녹차", "번역"), MlKitItemTranslator(models).translate(listOf("緑茶", "枝豆")))
            assertEquals(listOf(listOf("緑茶", "枝豆")), models.translations)
            assertEquals(3, models.downloads.size)
        }

    private class Models : ItemTranslationModels {
        val installed = mutableSetOf<String>()
        val downloads = mutableListOf<Pair<String, DownloadConditions>>()
        val translations = mutableListOf<List<String>>()
        var failLanguage: String? = null

        override suspend fun isDownloaded(language: String) = language in installed

        override suspend fun download(
            language: String,
            conditions: DownloadConditions,
        ) {
            downloads += language to conditions
            if (failLanguage == language) throw IOException()
            installed += language
        }

        override suspend fun translate(texts: List<String>): List<String> {
            translations += texts
            return listOf("녹차", "번역")
        }
    }
}
