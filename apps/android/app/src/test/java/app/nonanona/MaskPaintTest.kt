package app.nonanona

import app.nonanona.feature.receiptimport.MaskPaint
import app.nonanona.feature.receiptimport.MaskShape
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.awt.Color
import java.awt.RenderingHints
import java.awt.geom.Path2D
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.zip.CRC32
import javax.imageio.ImageIO

/** 가림이 사본 픽셀에 칠해졌는지 보는 규칙(#129). 굽기는 JVM 대역이고, 실제 Canvas 굽기는 에뮬레이터 E2E가 본다. */
class MaskPaintTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun photo(type: Int = BufferedImage.TYPE_INT_RGB): java.io.File {
        val image = BufferedImage(200, 120, type)
        val g = image.createGraphics()
        g.color = Color(250, 248, 240)
        g.fillRect(0, 0, 200, 120)
        g.color = Color(40, 40, 40)
        for (x in 10 until 190 step 6) g.fillRect(x, 10, 3, 100)
        g.dispose()
        return tmp.newFile().also { ImageIO.write(image, "png", it) }
    }

    private fun png(image: BufferedImage) = ByteArrayOutputStream().also { ImageIO.write(image, "png", it) }.toByteArray()

    private val band = MaskShape.Rect(20, 30, 180, 70)
    private val tilted = MaskShape.Quad(listOf(30.0, 170.0, 172.0, 32.0), listOf(80.0, 70.0, 100.0, 110.0))

    @Test
    fun nothingToPaintAcceptsTheUnchangedPhoto() {
        assertTrue(MaskPaint.isPainted(photo().readBytes()) { _, _ -> emptyList() })
        val sixteenBit = BufferedImage(200, 120, BufferedImage.TYPE_USHORT_GRAY)
        assertTrue("풀지 않는 형식이어도 칠할 것이 없으면 막지 않는다", MaskPaint.isPainted(png(sixteenBit)) { _, _ -> emptyList() })
    }

    @Test
    fun paintedBandsAndRestoredBoxesPass() {
        val shapes = listOf(band, tilted, MaskShape.Restore(MaskShape.Rect(60, 40, 100, 60)), MaskShape.Rect(70, 45, 80, 55))
        assertTrue(MaskPaint.isPainted(JvmFlattener.flatten(photo()) { _, _ -> shapes }) { _, _ -> shapes })
    }

    @Test
    fun antialiasedEdgesStillPass() {
        val source = ImageIO.read(photo())
        val g = source.createGraphics()
        g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON)
        g.color = Color.BLACK
        g.fill(
            Path2D.Double().apply {
                moveTo(tilted.xs[0], tilted.ys[0])
                for (i in 1 until 4) lineTo(tilted.xs[i], tilted.ys[i])
                closePath()
            },
        )
        g.dispose()
        assertTrue(MaskPaint.isPainted(png(source)) { _, _ -> listOf(tilted) })
    }

    @Test
    fun aSingleUnpaintedPixelInsideIsRefused() {
        val image = ImageIO.read(JvmFlattener.flatten(photo()) { _, _ -> listOf(band) }.inputStream())
        image.setRGB(100, 50, Color.WHITE.rgb)
        assertFalse(MaskPaint.isPainted(png(image)) { _, _ -> listOf(band) })
    }

    @Test
    fun rgbaCopiesAreReadAndTranslucentBlackIsNotPaint() {
        val image = BufferedImage(200, 120, BufferedImage.TYPE_INT_ARGB)
        image.createGraphics().apply { drawImage(ImageIO.read(photo()), 0, 0, null) }.dispose()
        image
            .createGraphics()
            .apply {
                color = Color.BLACK
                fillRect(20, 30, 160, 40)
            }.dispose()
        assertTrue(MaskPaint.isPainted(png(image)) { _, _ -> listOf(band) })
        image.setRGB(100, 50, 0x80000000.toInt())
        assertFalse(MaskPaint.isPainted(png(image)) { _, _ -> listOf(band) })
    }

    @Test
    fun grayCopiesAreRead() {
        val image = BufferedImage(200, 120, BufferedImage.TYPE_BYTE_GRAY)
        image
            .createGraphics()
            .apply {
                color = Color.WHITE
                fillRect(0, 0, 200, 120)
                color = Color.BLACK
                fillRect(20, 30, 160, 40)
            }.dispose()
        assertTrue(MaskPaint.isPainted(png(image)) { _, _ -> listOf(band) })
        assertFalse(MaskPaint.isPainted(png(image)) { _, _ -> listOf(tilted) })
    }

    /** 회색·RGB의 tRNS는 한 색을 투명으로 만든다. 검정을 투명색으로 지정한 사본은 칠한 것이 아니다(iOS도 거절). */
    @Test
    fun transparentColorKeyCopiesAreRefused() {
        val painted = JvmFlattener.flatten(photo()) { _, _ -> listOf(band) }
        assertTrue(MaskPaint.isPainted(painted) { _, _ -> listOf(band) })
        val body = byteArrayOf('t'.code.toByte(), 'R'.code.toByte(), 'N'.code.toByte(), 'S'.code.toByte(), 0, 0, 0, 0, 0, 0)
        val crc = CRC32().apply { update(body) }.value.toInt()
        val chunk =
            ByteBuffer
                .allocate(4 + body.size + 4)
                .putInt(6)
                .put(body)
                .putInt(crc)
                .array()
        val keyed = painted.copyOfRange(0, 33) + chunk + painted.copyOfRange(33, painted.size)
        assertFalse(MaskPaint.isPainted(keyed) { _, _ -> listOf(band) })
    }

    @Test
    fun unreadableCopyIsRefused() {
        assertFalse(MaskPaint.isPainted(byteArrayOf(1, 2, 3)) { _, _ -> listOf(band) })
        val sixteenBit = BufferedImage(200, 120, BufferedImage.TYPE_USHORT_GRAY)
        assertFalse(MaskPaint.isPainted(png(sixteenBit)) { _, _ -> listOf(band) })
    }

    /** 이전 확인분 비교(#129): 불투명 RGB 원본과 같은 픽셀의 RGBA 사본은 같은 픽셀이다(iOS와 같은 판정). 한 픽셀이라도 다르면 다르다. */
    @Test
    fun opaqueRgbAndRgbaWithTheSamePixelsAreTheSame() {
        val rgb = ImageIO.read(photo())
        val rgba = BufferedImage(rgb.width, rgb.height, BufferedImage.TYPE_INT_ARGB)
        rgba.createGraphics().apply { drawImage(rgb, 0, 0, null) }.dispose()
        val (reference, copy) = png(rgb) to png(rgba)
        assertEquals("RGB", 2, reference[25].toInt())
        assertEquals("RGBA", 6, copy[25].toInt())
        assertTrue(MaskPaint.samePixels(reference, copy))
        rgba.setRGB(100, 60, 0xFF000000.toInt())
        assertFalse(MaskPaint.samePixels(reference, png(rgba)))
    }
}
