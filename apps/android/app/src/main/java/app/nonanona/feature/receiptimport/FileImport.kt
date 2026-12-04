package app.nonanona.feature.receiptimport

import java.io.Closeable
import java.io.IOException

/** 공유·선택으로 받은 파일 하나. 사진은 그대로, PDF는 기기 안에서 쪽마다 이미지로 바꿔 사진 한 장으로 담는다. */
sealed interface IncomingFile {
    class Photo(
        val photo: IncomingPhoto,
    ) : IncomingFile

    /** [open]은 부를 때마다 새로 연다(쪽을 그리지 못한 PDF를 빼고 다시 담을 때). */
    class Pdf(
        val open: () -> PdfDocument,
    ) : IncomingFile
}

/** 연 PDF. [page]가 돌려준 이미지는 열 때마다 그 쪽 하나만 그린다. 텍스트 층은 읽지 않는다. */
interface PdfDocument : Closeable {
    val pageCount: Int

    fun page(index: Int): IncomingPhoto
}

enum class PdfFailure {
    /** 암호가 걸려 있다. */
    Locked,

    /** 깨졌거나 PDF가 아니다. 쪽을 그리다 실패한 것도 여기에 든다. */
    Unreadable,
}

class PdfOpenException(
    val failure: PdfFailure,
    cause: Throwable? = null,
) : IOException(failure.name, cause)

/** 담지 못한 파일의 이유. 나머지 파일은 그대로 담는다. */
enum class SkippedFile {
    Locked,
    Unreadable,

    /** 이 PDF까지 담으면 한 번에 담는 상한([MAX_IMPORT_PAGES])을 넘는다. 앞 쪽만 잘라 담지 않는다. */
    TooManyPages,
}

data class ImportOutcome(
    /** 받은 순서대로 [ReceiptDraftStore.MAX_PHOTOS]장씩 나눈 초안. 저장에 실패했으면 비어 있다. */
    val drafts: List<ReceiptDraft>,
    val skipped: List<SkippedFile>,
    /** 기기 저장소에 쓰지 못해 이번 가져오기를 모두 되돌렸다. */
    val storageFailed: Boolean = false,
) {
    val photoCount: Int get() = drafts.sumOf { it.photos.size }
}

/** 한 번 가져오기에서 담는 사진과 PDF 쪽의 합계 상한(사용자 결정 2026-12-05, iOS와 같다). */
const val MAX_IMPORT_PAGES = 30

/** 쪽을 그리다 실패했다. 어느 파일인지 알아야 그 PDF만 빼고 다시 담는다. */
private class PageRenderException(
    val fileIndex: Int,
    cause: Throwable,
) : IOException(cause)

/**
 * 받은 파일을 순서대로 펼쳐 [ReceiptDraftStore.MAX_PHOTOS]장씩 초안에 담는다. 사진(공유·고르기에서 최대 10장)이 먼저 자리를 잡고,
 * PDF는 받은 순서대로 남은 쪽 수 안에서 담는다. 쪽은 저장소가 쓸 때 한 쪽씩 그려 PNG로 쓰고, PDF 원본은 초안에 두지 않는다.
 * 암호가 걸렸거나 열 수 없는 PDF, 상한을 넘기는 PDF는 건너뛴다. 연 뒤 쪽을 그리지 못한 PDF가 있으면 이번에 만든 초안을 지우고
 * 그 PDF만 빼고 다시 담는다. 저장소에 쓰지 못하면 이번에 만든 초안을 모두 지운다(다시 시도해도 중복이 생기지 않게).
 */
fun ReceiptDraftStore.importFiles(
    source: DraftSource,
    files: List<IncomingFile>,
): ImportOutcome {
    val unreadable = mutableSetOf<Int>()
    while (true) {
        val skipped = mutableListOf<SkippedFile>()
        val opened = mutableListOf<PdfDocument>()
        val drafts = mutableListOf<ReceiptDraft>()
        try {
            var remaining = MAX_IMPORT_PAGES - files.count { it is IncomingFile.Photo }
            val photos = mutableListOf<IncomingPhoto>()
            files.forEachIndexed { index, file ->
                if (file is IncomingFile.Photo) {
                    photos += file.photo
                    return@forEachIndexed
                }
                if (index in unreadable) {
                    skipped += SkippedFile.Unreadable
                    return@forEachIndexed
                }
                val document =
                    try {
                        (file as IncomingFile.Pdf).open().also { opened += it }
                    } catch (e: IOException) {
                        val locked = e is PdfOpenException && e.failure == PdfFailure.Locked
                        skipped += if (locked) SkippedFile.Locked else SkippedFile.Unreadable
                        return@forEachIndexed
                    }
                when {
                    document.pageCount <= 0 -> {
                        skipped += SkippedFile.Unreadable
                    }

                    document.pageCount > remaining -> {
                        skipped += SkippedFile.TooManyPages
                    }

                    else -> {
                        remaining -= document.pageCount
                        photos += (0 until document.pageCount).map { page -> document.page(page).failingAs(index) }
                    }
                }
            }
            photos.chunked(ReceiptDraftStore.MAX_PHOTOS).forEach { drafts += create(source, it) }
            return ImportOutcome(drafts, skipped)
        } catch (e: PageRenderException) {
            drafts.forEach { delete(it.id) }
            unreadable += e.fileIndex
        } catch (e: IOException) {
            drafts.forEach { delete(it.id) }
            return ImportOutcome(emptyList(), emptyList(), storageFailed = true)
        } finally {
            opened.forEach { runCatching { it.close() } }
        }
    }
}

private fun IncomingPhoto.failingAs(fileIndex: Int) =
    IncomingPhoto(fileExtension) {
        try {
            open()
        } catch (e: PdfOpenException) {
            throw PageRenderException(fileIndex, e)
        }
    }
