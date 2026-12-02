package app.nonanona.feature.receiptimport

import com.google.android.gms.tasks.Task
import com.google.mlkit.common.MlKitException
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.common.model.RemoteModelManager
import com.google.mlkit.nl.translate.TranslateLanguage
import com.google.mlkit.nl.translate.TranslateRemoteModel
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.TranslatorOptions
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** 일본어→한국어 기기 번역을 지금 쓸 수 있는가. */
enum class ItemTranslationAvailability {
    Ready,
    NeedsDownload,
}

class ItemTranslationException : Exception("item translation failed")

class ItemTranslationModelsMissing : Exception("item translation models missing")

/** 품목 이름의 기기 안 번역. 결과는 사용자가 고칠 수 있는 제안이다. */
interface ItemNameTranslator {
    val source: ItemPlanLine.NameSource

    suspend fun availability(): ItemTranslationAvailability

    /** 사용자가 언어 받기를 눌렀을 때만 호출한다. */
    suspend fun downloadModels()

    /** 들어온 순서대로 번역을 돌려준다. 하나라도 실패하면 던진다(부분 결과를 쓰지 않는다). */
    suspend fun translate(texts: List<String>): List<String>
}

internal class MlKitItemTranslator(
    private val models: ItemTranslationModels = MlKitTranslationModels,
) : ItemNameTranslator {
    override val source = ItemPlanLine.NameSource.MlKit
    private val downloadLock = Mutex()
    private val languages = listOf(TranslateLanguage.JAPANESE, TranslateLanguage.KOREAN)

    override suspend fun availability(): ItemTranslationAvailability =
        if (languages.all { models.isDownloaded(it) }) ItemTranslationAvailability.Ready else ItemTranslationAvailability.NeedsDownload

    override suspend fun downloadModels() {
        downloadLock.withLock {
            val conditions = DownloadConditions.Builder().requireWifi().build()
            for (language in languages) {
                if (!models.isDownloaded(language)) models.download(language, conditions)
            }
        }
    }

    override suspend fun translate(texts: List<String>): List<String> {
        if (availability() != ItemTranslationAvailability.Ready) throw ItemTranslationModelsMissing()
        return models.translate(texts)
    }
}

internal interface ItemTranslationModels {
    suspend fun isDownloaded(language: String): Boolean

    suspend fun download(
        language: String,
        conditions: DownloadConditions,
    )

    suspend fun translate(texts: List<String>): List<String>
}

private object MlKitTranslationModels : ItemTranslationModels {
    override suspend fun isDownloaded(language: String): Boolean =
        RemoteModelManager.getInstance().isModelDownloaded(TranslateRemoteModel.Builder(language).build()).awaitCompletion()

    override suspend fun download(
        language: String,
        conditions: DownloadConditions,
    ) {
        RemoteModelManager.getInstance().download(TranslateRemoteModel.Builder(language).build(), conditions).awaitCompletion()
    }

    override suspend fun translate(texts: List<String>): List<String> {
        val options =
            TranslatorOptions
                .Builder()
                .setSourceLanguage(TranslateLanguage.JAPANESE)
                .setTargetLanguage(TranslateLanguage.KOREAN)
                .build()
        try {
            return Translation.getClient(options).use { translator ->
                texts.map { translator.translate(it).awaitCompletion() }
            }
        } catch (error: MlKitException) {
            if (error.errorCode == MlKitException.NOT_FOUND) throw ItemTranslationModelsMissing()
            throw error
        }
    }
}

private suspend fun <T> Task<T>.awaitCompletion(): T =
    suspendCancellableCoroutine { continuation ->
        addOnCompleteListener { task ->
            if (task.isSuccessful) {
                continuation.resume(task.result)
            } else {
                continuation.resumeWithException(task.exception ?: ItemTranslationException())
            }
        }
    }
