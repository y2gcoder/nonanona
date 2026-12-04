package app.nonanona

import android.app.Activity
import android.app.Instrumentation
import android.graphics.BitmapFactory
import android.graphics.Color
import android.os.Bundle
import android.os.Debug
import android.os.SystemClock
import app.nonanona.feature.receiptimport.CanvasReceiptFlattener
import app.nonanona.feature.receiptimport.DraftSource
import app.nonanona.feature.receiptimport.ImportOutcome
import app.nonanona.feature.receiptimport.IncomingFile
import app.nonanona.feature.receiptimport.MaskedArtifact
import app.nonanona.feature.receiptimport.MlKitReceiptRecognizer
import app.nonanona.feature.receiptimport.OcrProposal
import app.nonanona.feature.receiptimport.PdfFailure
import app.nonanona.feature.receiptimport.PdfOpenException
import app.nonanona.feature.receiptimport.PdfPages
import app.nonanona.feature.receiptimport.PdfRenderSize
import app.nonanona.feature.receiptimport.PngChunks
import app.nonanona.feature.receiptimport.ProposalBuilder
import app.nonanona.feature.receiptimport.ReceiptDraftStore
import app.nonanona.feature.receiptimport.SkippedFile
import app.nonanona.feature.receiptimport.importFiles
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * 실제 PdfRenderer·ML Kit으로 PDF 가져오기를 확인한다. 가상 PDF(apps/fixtures/pdf)를 앱 전용 폴더 `files/pdf-fixtures`에 넣은 뒤 실행한다.
 * 인자 `sweep`(쉼표로 나눈 DPI)을 주면 해상도마다 페이지를 그려 OCR 제안을 정답·사진 원본과 비교한 JSON 줄을 낸다.
 */
class PdfImportInstrumentation : Instrumentation() {
    private val out = StringBuilder()
    private val failures = mutableListOf<String>()
    private var sweep: List<Int> = emptyList()

    override fun onCreate(arguments: Bundle) {
        super.onCreate(arguments)
        sweep =
            arguments
                .getString("sweep")
                .orEmpty()
                .split(",")
                .mapNotNull { it.trim().toIntOrNull() }
        start()
    }

    override fun onStart() {
        val fixtures = File(targetContext.filesDir, "pdf-fixtures")
        val work = File(targetContext.cacheDir, "pdf-instrumentation").apply { deleteRecursively() }
        val scratch = File(work, "scratch")
        try {
            checkOpen(fixtures, scratch)
            checkMaskFreeCopy(fixtures, work, scratch)
            checkImport(fixtures, work, scratch)
            if (sweep.isNotEmpty()) sweepResolution(fixtures, work, scratch)
        } catch (e: Throwable) {
            failures += "crash: $e"
        } finally {
            work.deleteRecursively()
        }
        out.append(if (failures.isEmpty()) "PASS pdf import\n" else failures.joinToString("\n", postfix = "\n"))
        finish(
            if (failures.isEmpty()) Activity.RESULT_OK else Activity.RESULT_CANCELED,
            Bundle().apply { putString("stream", out.toString()) },
        )
    }

    private fun check(
        ok: Boolean,
        message: String,
    ) {
        if (ok) out.append("ok $message\n") else failures += "FAIL $message"
    }

    private fun pdf(
        fixtures: File,
        name: String,
        scratch: File,
        dpi: Int = PdfRenderSize.DPI,
    ) = PdfPages.open({ File(fixtures, name).inputStream() }, scratch, dpi)

    private fun checkOpen(
        fixtures: File,
        scratch: File,
    ) {
        for ((name, expected) in listOf("encrypted.pdf" to PdfFailure.Locked, "broken.pdf" to PdfFailure.Unreadable)) {
            val failure = runCatching { pdf(fixtures, name, scratch).close() }.exceptionOrNull()
            check((failure as? PdfOpenException)?.failure == expected, "$name fails as $expected (got $failure)")
        }
        check(scratch.listFiles().orEmpty().isEmpty(), "no PDF copy left after a failed open")
        pdf(fixtures, "text-receipts.pdf", scratch).use { document ->
            check(document.pageCount == 2, "text-receipts.pdf has 2 pages")
            val png = document.render(0)
            val bitmap = BitmapFactory.decodeByteArray(png, 0, png.size)
            check(bitmap.width to bitmap.height == PdfRenderSize.of(595, 842), "A4 page renders at ${bitmap.width}x${bitmap.height}")
            check(bitmap.getPixel(0, 0) == Color.WHITE, "page background is white")
            check(scratch.listFiles().orEmpty().size == 1, "PDF copy stays in app cache while open")
        }
        check(scratch.listFiles().orEmpty().isEmpty(), "PDF copy deleted on close")
    }

    /**
     * 가릴 곳이 없는 쪽의 사본은 쪽 그림과 픽셀이 같다. 바이트가 다른 것은 사본이 보조 청크(sBIT)를 버리기 때문뿐이다.
     * 기기 경계(outboundReceipts)는 사본이 원본과 같으면 묶음 전체를 거절하므로, 쪽 그림에서 보조 청크를 빼면 이 확인이 깨진다(#126).
     */
    private fun checkMaskFreeCopy(
        fixtures: File,
        work: File,
        scratch: File,
    ) {
        val page = File(work.apply { mkdirs() }, "mask-free-page.png")
        pdf(fixtures, "text-receipts.pdf", scratch).use { page.writeBytes(it.render(0)) }
        val original = page.readBytes()
        val copy = MaskedArtifact.flatten(CanvasReceiptFlattener, page) { _, _ -> emptyList() }.pngBytes
        check(!copy.contentEquals(original), "mask-free copy differs from its page bytes")
        check(
            PngChunks.stripAncillary(original).contentEquals(copy),
            "mask-free copy equals its page without ancillary chunks ${PngChunks.names(original) - PngChunks.names(copy).toSet()}",
        )
    }

    private fun checkImport(
        fixtures: File,
        work: File,
        scratch: File,
    ) {
        val store = ReceiptDraftStore(File(work, "store"))
        val names = listOf("scanned-receipts.pdf", "encrypted.pdf", "broken.pdf", "text-receipts.pdf")
        val outcome =
            store.importFiles(
                DraftSource.Share,
                names.map { name -> IncomingFile.Pdf { pdf(fixtures, name, scratch) } },
            ) as ImportOutcome.Saved
        check(
            outcome.drafts.map {
                it.photos.size
            } == listOf(6),
            "pages of both readable PDFs fill one draft: ${outcome.drafts.map { it.photos.size }}",
        )
        check(
            outcome.skipped == listOf(SkippedFile.Locked, SkippedFile.Unreadable),
            "locked and broken PDFs reported, others kept: ${outcome.skipped}",
        )
        val stored = File(work, "store").walkTopDown().filter { it.isFile }.toList()
        val pages = stored.filter { it.name != "draft.properties" }
        check(
            pages.size == 6 &&
                pages.all {
                    it.extension == "png" && it.readBytes().startsWith("\u0089PNG")
                },
            "drafts hold only page PNGs: $stored",
        )
        check(stored.none { it.readBytes().startsWith("%PDF") }, "no PDF bytes in draft folders")
        check(scratch.listFiles().orEmpty().isEmpty(), "no PDF copy left after import")
    }

    /** 해상도마다 렌더 → OCR → 제안을 정답과 비교한다. 스캔 페이지는 원본 사진의 결과도 함께 낸다. */
    private fun sweepResolution(
        fixtures: File,
        work: File,
        scratch: File,
    ) {
        val truth = JSONObject(File(fixtures, "ground-truth.json").readText())
        val recognizer = MlKitReceiptRecognizer()
        val photos = mutableMapOf<String, JSONObject>()
        for (name in listOf("scanned-receipts.pdf", "text-receipts.pdf")) {
            val pages = truth.getJSONArray(name)
            for (dpi in sweep) {
                pdf(fixtures, name, scratch, dpi).use { document ->
                    for (index in 0 until document.pageCount) {
                        val expected = pages.getJSONObject(index)
                        val file = File(work, "page.png")
                        val started = SystemClock.elapsedRealtime()
                        file.writeBytes(document.render(index))
                        val rendered = SystemClock.elapsedRealtime()
                        val result = score(expected, recognizer, file)
                        result
                            .put("pdf", name)
                            .put("page", index + 1)
                            .put("dpi", dpi)
                            .put("renderMs", rendered - started)
                            .put("ocrMs", SystemClock.elapsedRealtime() - rendered)
                            .put("pngBytes", file.length())
                            .put("nativeHeapMb", Debug.getNativeHeapAllocatedSize() / 1_000_000)
                        out.append("SWEEP ").append(result).append('\n')
                        val source = expected.optString("source")
                        if (source.isNotEmpty() && source !in photos) {
                            val photo = File(fixtures, source.substringAfter('/'))
                            photos[source] = score(expected, recognizer, photo, sourceBoxes = true).put("source", source)
                        }
                    }
                }
            }
        }
        photos.values.forEach { out.append("PHOTO ").append(it).append('\n') }
    }

    private fun score(
        expected: JSONObject,
        recognizer: MlKitReceiptRecognizer,
        file: File,
        sourceBoxes: Boolean = false,
    ): JSONObject {
        val bitmap = BitmapFactory.decodeFile(file.path)
        val result = JSONObject().put("ref", expected.getString("ref")).put("px", "${bitmap.width}x${bitmap.height}")
        val proposal =
            try {
                ProposalBuilder.make(recognizer.recognize(file))
            } catch (e: Exception) {
                return result.put("failure", e.message)
            }
        val fields = proposal.fields
        result
            .put("date", fields.date == expected.getString("date"))
            .put("total", fields.amountMinor == expected.getLong("total"))
            .put("currency", fields.currency == expected.getString("currency"))
            .put("merchant", fields.merchant == expected.getString("merchant"))
        val sensitive = expected.getJSONArray("sensitive")
        // 원본 사진의 정답 상자는 사진 픽셀 좌표라 페이지 비율을 쓸 수 없다. 사진 결과는 페이지와 같은 기준(가린 줄 수)으로만 비교한다.
        if (!sourceBoxes) result.put("masked", "${covered(proposal, sensitive)}/${sensitive.length()}")
        result.put("suggested", proposal.suggestedMaskLineIds.size).put("maskDoubts", proposal.maskCheck.doubts.size)
        return result
    }

    /** 정답의 민감 상자(페이지 비율) 중 가림 후보 줄이 절반 넘게 덮는 수. */
    private fun covered(
        proposal: OcrProposal,
        sensitive: JSONArray,
    ): Int {
        val suggested = proposal.ocr.lines.filter { it.id in proposal.suggestedMaskLineIds }
        return (0 until sensitive.length()).count { i ->
            val b = sensitive.getJSONObject(i).getJSONArray("box")
            val (l, t, r, bottom) = (0..3).map(b::getDouble)
            val area = (r - l) * (bottom - t)
            suggested.any { line ->
                val w = minOf(r, line.x + line.width) - maxOf(l, line.x)
                val h = minOf(bottom, line.y + line.height) - maxOf(t, line.y)
                w > 0 && h > 0 && w * h > area / 2
            }
        }
    }

    private fun ByteArray.startsWith(prefix: String) = size >= prefix.length && prefix.indices.all { this[it] == prefix[it].code.toByte() }
}
