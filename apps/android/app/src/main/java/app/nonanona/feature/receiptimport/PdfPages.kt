package app.nonanona.feature.receiptimport

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream

/**
 * PdfRenderer로 PDF 페이지를 PNG로 그린다. 페이지 비트맵은 한 번에 하나만 만들고 PNG로 쓴 뒤 바로 놓는다.
 * 원본 PDF는 앱 전용 캐시에 잠깐 복사해 열고(렌더러가 탐색 가능한 파일을 요구한다) 닫을 때 지운다. 텍스트 층은 읽지 않는다.
 */
class PdfPages private constructor(
    private val copy: File,
    private val descriptor: ParcelFileDescriptor,
    private val renderer: PdfRenderer,
    private val dpi: Int,
) : PdfDocument {
    override val pageCount: Int get() = renderer.pageCount

    override fun page(index: Int): IncomingPhoto = IncomingPhoto("png") { ByteArrayInputStream(render(index)) }

    /** 렌더러는 페이지를 한 번에 하나만 열 수 있다. 같은 문서를 여러 스레드가 그리지 않게 잠근다. */
    @Synchronized
    fun render(index: Int): ByteArray =
        try {
            renderer.openPage(index).use { page ->
                val (width, height) = PdfRenderSize.of(page.width, page.height, dpi)
                val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                try {
                    // 투명 바탕은 PNG에서 검게 읽힐 수 있어 종이처럼 흰 바탕을 깐다.
                    bitmap.eraseColor(Color.WHITE)
                    val scale = Matrix().apply { setScale(width / page.width.toFloat(), height / page.height.toFloat()) }
                    page.render(bitmap, null, scale, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
                } finally {
                    bitmap.recycle()
                }
            }
        } catch (e: RuntimeException) {
            throw PdfOpenException(PdfFailure.Unreadable, e)
        }

    override fun close() {
        runCatching { renderer.close() }
        runCatching { descriptor.close() }
        copy.delete()
    }

    companion object {
        /** [scratch] 폴더에 복사해 연다. 암호가 걸렸거나 깨졌으면 [PdfOpenException]. */
        fun open(
            input: () -> InputStream,
            scratch: File,
            dpi: Int = PdfRenderSize.DPI,
        ): PdfPages {
            scratch.mkdirs()
            val copy = File.createTempFile("import-", ".pdf", scratch)
            try {
                input().use { source -> copy.outputStream().use { source.copyTo(it) } }
            } catch (e: IOException) {
                copy.delete()
                throw e
            }
            var descriptor: ParcelFileDescriptor? = null
            try {
                descriptor = ParcelFileDescriptor.open(copy, ParcelFileDescriptor.MODE_READ_ONLY)
                return PdfPages(copy, descriptor, PdfRenderer(descriptor), dpi)
            } catch (e: SecurityException) {
                descriptor?.close()
                copy.delete()
                throw PdfOpenException(PdfFailure.Locked, e)
            } catch (e: IOException) {
                descriptor?.close()
                copy.delete()
                throw PdfOpenException(PdfFailure.Unreadable, e)
            } catch (e: RuntimeException) {
                descriptor?.close()
                copy.delete()
                throw PdfOpenException(PdfFailure.Unreadable, e)
            }
        }
    }
}

const val PDF_MIME_TYPE = "application/pdf"

/** 공유·선택으로 받은 URI를 사진이나 PDF로 나눈다. [scratch]는 PDF를 잠깐 복사할 앱 전용 폴더다. */
fun ContentResolver.incomingFile(
    uri: Uri,
    scratch: File,
): IncomingFile {
    val type = mimeType(uri)
    return when {
        type == PDF_MIME_TYPE -> IncomingFile.Pdf { PdfPages.open({ openShared(uri) }, scratch) }
        type?.startsWith("image/") == true -> IncomingFile.Photo(incomingPhoto(uri))
        else -> IncomingFile.Unsupported
    }
}
