package app.nonanona.feature.receiptimport

import kotlin.math.floor
import kotlin.math.min

/** 영수증 이미지를 읽는 크기 규칙. 사진 디코딩과 PDF 페이지 렌더가 같은 상한을 쓴다. */
internal object ImageScale {
    /** OCR·굽기 디코딩의 기본 상한. */
    const val MAX_PX = 3000

    /**
     * 긴 변이 [maxPx] 이하가 되도록 2의 거듭제곱으로 줄여 읽는 배율(가로세로 비율은 그대로).
     * 세로로 긴 영수증(긴 변이 짧은 변의 2배 이상)은 글자가 작아지지 않게 짧은 변 [maxPx]/2, 긴 변 [maxPx]×3까지 둔다.
     */
    fun sample(
        width: Int,
        height: Int,
        maxPx: Int = MAX_PX,
    ): Int {
        var sample = 1
        val long = maxOf(width, height)
        val short = minOf(width, height)
        if (long >= 2 * short) {
            while (short / sample > maxPx / 2 || long / sample > maxPx * 3) sample *= 2
        } else {
            while (long / sample > maxPx) sample *= 2
        }
        return sample
    }
}

/**
 * PDF 페이지(포인트, 1/72인치)를 그릴 픽셀 크기. [DPI]로 그리되, 사진 디코딩이 줄이지 않는 크기([ImageScale.sample]이 1)를 넘지 않는다.
 * 더 크게 그리면 디코딩이 2의 거듭제곱으로 줄여 읽어 오히려 글자가 작아진다.
 */
internal object PdfRenderSize {
    const val DPI = 200

    fun of(
        widthPt: Int,
        heightPt: Int,
        dpi: Int = DPI,
    ): Pair<Int, Int> {
        val w = widthPt.coerceAtLeast(1).toDouble()
        val h = heightPt.coerceAtLeast(1).toDouble()
        val long = maxOf(w, h)
        val short = minOf(w, h)
        val cap =
            if (long >= 2 * short) {
                min(ImageScale.MAX_PX / 2 / short, ImageScale.MAX_PX * 3 / long)
            } else {
                ImageScale.MAX_PX / long
            }
        var scale = min(dpi / 72.0, cap)
        while (true) {
            val px = floor(w * scale).toInt().coerceAtLeast(1) to floor(h * scale).toInt().coerceAtLeast(1)
            if (ImageScale.sample(px.first, px.second) == 1) return px
            scale *= 0.99
        }
    }
}
