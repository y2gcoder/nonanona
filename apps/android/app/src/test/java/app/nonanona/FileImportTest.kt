package app.nonanona

import app.nonanona.feature.receiptimport.DraftSource
import app.nonanona.feature.receiptimport.ImageScale
import app.nonanona.feature.receiptimport.ImportOutcome
import app.nonanona.feature.receiptimport.IncomingFile
import app.nonanona.feature.receiptimport.IncomingPhoto
import app.nonanona.feature.receiptimport.MAX_IMPORT_PAGES
import app.nonanona.feature.receiptimport.PdfDocument
import app.nonanona.feature.receiptimport.PdfFailure
import app.nonanona.feature.receiptimport.PdfOpenException
import app.nonanona.feature.receiptimport.PdfRenderSize
import app.nonanona.feature.receiptimport.ReceiptDraft
import app.nonanona.feature.receiptimport.ReceiptDraftStore
import app.nonanona.feature.receiptimport.SkippedFile
import app.nonanona.feature.receiptimport.importFiles
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.IOException
import kotlin.math.roundToInt

class FileImportTest {
    @get:Rule val tmp = TemporaryFolder()

    /** 페이지 이미지는 저장소가 열 때 그린다. 그린 횟수를 센다. */
    private class FakePdf(
        override val pageCount: Int,
        private val name: String,
        private val failAt: Int? = null,
    ) : PdfDocument {
        var rendered = 0
        var closed = false

        override fun page(index: Int) =
            IncomingPhoto("png") {
                if (index == failAt) throw PdfOpenException(PdfFailure.Unreadable)
                rendered++
                ByteArrayInputStream("$name${index + 1}".toByteArray())
            }

        override fun close() {
            closed = true
        }
    }

    private fun photo(bytes: ByteArray) = IncomingFile.Photo(IncomingPhoto("jpg") { ByteArrayInputStream(bytes) })

    private fun pdf(document: FakePdf) = IncomingFile.Pdf { document.also { it.closed = false } }

    private fun ReceiptDraft.contents() = photos.map { String(it.readBytes()) }

    private fun ReceiptDraftStore.saved(vararg files: IncomingFile) = importFiles(DraftSource.Share, files.toList()) as ImportOutcome.Saved

    @Test
    fun pagesAndPhotosFillDraftsOfTenInOrderAndSkippedPdfsDoNotStopOthers() {
        val store = ReceiptDraftStore(tmp.newFolder("root"))
        val twelve = FakePdf(12, "a")
        val two = FakePdf(2, "b")
        val sixteen = FakePdf(16, "c")

        val outcome =
            store.saved(
                photo("photo".toByteArray()),
                IncomingFile.Pdf { throw PdfOpenException(PdfFailure.Locked) },
                pdf(twelve),
                IncomingFile.Pdf { throw PdfOpenException(PdfFailure.Unreadable) },
                pdf(two),
                pdf(sixteen),
            )

        assertEquals(listOf(SkippedFile.Locked, SkippedFile.Unreadable, SkippedFile.TooManyPages), outcome.skipped)
        assertEquals(
            listOf(listOf("photo") + (1..9).map { "a$it" }, listOf("a10", "a11", "a12", "b1", "b2")),
            outcome.drafts.map { it.contents() },
        )
        assertEquals(15, outcome.photoCount)
        assertEquals("a PDF over the limit is not cut to fit", 0, sixteen.rendered)
        assertTrue(twelve.closed && two.closed && sixteen.closed)
        assertEquals(listOf("photo-01.jpg") + (2..10).map { "photo-%02d.png".format(it) }, outcome.drafts[0].photos.map { it.name })
        assertEquals(outcome.drafts.map { it.id }.toSet(), store.list().map { it.id }.toSet())
    }

    @Test
    fun thirtyPagesFitAndAThirtyOnePagePdfIsSkippedWhole() {
        val store = ReceiptDraftStore(tmp.newFolder("root"))
        val thirty = FakePdf(30, "a")
        assertEquals(listOf(10, 10, 10), store.saved(pdf(thirty)).drafts.map { it.photos.size })

        val long = FakePdf(31, "b")
        val outcome = store.saved(pdf(long), pdf(FakePdf(3, "c")))

        assertEquals(listOf(SkippedFile.TooManyPages), outcome.skipped)
        assertEquals(listOf(listOf("c1", "c2", "c3")), outcome.drafts.map { it.contents() })
        assertEquals(0, long.rendered)
    }

    @Test
    fun photosTakeTheirPlaceBeforeEarlierPdfs() {
        val store = ReceiptDraftStore(tmp.newFolder("root"))
        val photos = (1..10).map { photo("p$it".toByteArray()) }

        val outcome = store.saved(pdf(FakePdf(21, "a")), *photos.toTypedArray())

        assertEquals(listOf(SkippedFile.TooManyPages), outcome.skipped)
        assertEquals(listOf((1..10).map { "p$it" }), outcome.drafts.map { it.contents() })
    }

    @Test
    fun pdfThatFailsToRenderIsDroppedAndTheRestIsImportedWithoutHalfDrafts() {
        val root = tmp.newFolder("root")
        val store = ReceiptDraftStore(root)
        val good = FakePdf(5, "a")
        val broken = FakePdf(12, "b", failAt = 10)

        val files = listOf(pdf(good), pdf(broken), photo("photo".toByteArray()))
        val outcome = store.importFiles(DraftSource.Picker, files) as ImportOutcome.Saved

        assertEquals(listOf(SkippedFile.Unreadable), outcome.skipped)
        assertEquals(listOf(listOf("a1", "a2", "a3", "a4", "a5", "photo")), outcome.drafts.map { it.contents() })
        assertEquals(outcome.drafts.map { it.id }, store.list().map { it.id })
        assertTrue(good.closed && broken.closed)
        assertEquals(listOf(outcome.drafts.single().id), root.resolve("drafts").list()!!.toList())
    }

    @Test
    fun storageFailureRollsBackEveryDraftOfTheImport() {
        val root = tmp.newFolder("root")
        val store = ReceiptDraftStore(root)
        val failing = IncomingPhoto("png") { throw IOException("disk full") }
        val pdfDraft = FakePdf(10, "a")

        val outcome = store.importFiles(DraftSource.Share, listOf(pdf(pdfDraft), IncomingFile.Pdf { FailingPdf(failing) }))

        assertEquals(ImportOutcome.StorageFailed, outcome)
        assertTrue(store.list().isEmpty())
        assertTrue(root.resolve("drafts").list()!!.isEmpty())
    }

    /** 쪽 이미지를 쓰다 입출력 오류가 난다(그리기 실패가 아니라 저장 실패). */
    private class FailingPdf(
        private val page: IncomingPhoto,
    ) : PdfDocument {
        override val pageCount = 1

        override fun page(index: Int) = page

        override fun close() = Unit
    }

    @Test
    fun emptyPdfIsUnreadable() {
        val store = ReceiptDraftStore(tmp.newFolder("root"))
        val empty = FakePdf(0, "a")

        val outcome = store.saved(pdf(empty))

        assertEquals(listOf(SkippedFile.Unreadable), outcome.skipped)
        assertTrue(outcome.drafts.isEmpty())
        assertTrue(empty.closed)
    }

    @Test
    fun photosAndPagesSharedTogetherFillDraftsOfTenUpToThirty() {
        val store = ReceiptDraftStore(tmp.newFolder("root"))

        fun photos(n: Int) = (1..n).map { photo("p$it".toByteArray()) }.toTypedArray()

        assertEquals(listOf(10, 2), store.saved(*photos(1), pdf(FakePdf(11, "a"))).drafts.map { it.photos.size })
        assertEquals(listOf(10, 3), store.saved(*photos(11), pdf(FakePdf(2, "a"))).drafts.map { it.photos.size })
        assertEquals(listOf(10, 10, 10), store.saved(*photos(1), pdf(FakePdf(29, "a"))).drafts.map { it.photos.size })
        val over = store.saved(*photos(1), pdf(FakePdf(30, "a")))
        assertEquals(listOf(1), over.drafts.map { it.photos.size })
        assertEquals(listOf(SkippedFile.TooManyPages), over.skipped)
        val photosOnly = store.saved(*photos(MAX_IMPORT_PAGES)).drafts.map { it.photos.size }
        assertEquals("photos alone up to the limit are split, not refused", listOf(10, 10, 10), photosOnly)
    }

    @Test
    fun morePhotosThanTheLimitAreRefusedWholeNotCut() {
        val store = ReceiptDraftStore(tmp.newFolder("root"))
        val photos = (1..MAX_IMPORT_PAGES + 1).map { photo("p$it".toByteArray()) }

        assertEquals(ImportOutcome.TooManyPhotos, store.importFiles(DraftSource.Share, photos))
        assertTrue(store.list().isEmpty())
    }

    @Test
    fun filesThatAreNeitherPhotoNorPdfAreSkippedAndReported() {
        val store = ReceiptDraftStore(tmp.newFolder("root"))

        val outcome = store.saved(IncomingFile.Unsupported, photo("p".toByteArray()), IncomingFile.Unsupported)

        assertEquals(listOf(SkippedFile.Unsupported, SkippedFile.Unsupported), outcome.skipped)
        assertEquals(listOf(listOf("p")), outcome.drafts.map { it.contents() })
        assertTrue(store.saved(IncomingFile.Unsupported).drafts.isEmpty())
    }

    @Test
    fun renderSizeUsesDpiAndNeverMakesTheDecoderShrinkThePage() {
        val dpi = PdfRenderSize.DPI
        assertEquals((595 * dpi / 72.0).toInt() to (842 * dpi / 72.0).toInt(), PdfRenderSize.of(595, 842))
        val sizes =
            listOf(595 to 842, 842 to 595, 612 to 792, 227 to 850, 227 to 2400, 100 to 5000, 2384 to 3370, 1 to 1, 14400 to 14400)
        for ((w, h) in sizes) {
            for (d in listOf(72, 150, 200, 300, 600)) {
                val (pw, ph) = PdfRenderSize.of(w, h, d)
                assertEquals("$w x $h at $d dpi renders $pw x $ph", 1, ImageScale.sample(pw, ph))
                assertTrue("$w x $h at $d dpi exceeds dpi", pw <= (w * d / 72.0).roundToInt() + 1)
                assertEquals("aspect kept for $w x $h", w.toDouble() / h, pw.toDouble() / ph, 0.02)
            }
        }
        // A3를 높은 DPI로 그리면 긴 변이 디코딩 상한에 맞춰진다.
        assertTrue(PdfRenderSize.of(842, 1191, 600).second in 2990..3000)
        // 긴 영수증(세로가 가로의 2배 이상)은 짧은 변 1,500px·긴 변 9,000px까지 둔다.
        assertTrue(PdfRenderSize.of(227, 2400, 600).second in 8990..9000)
        assertTrue(PdfRenderSize.of(600, 1300, 600).first in 1490..1500)
    }
}
