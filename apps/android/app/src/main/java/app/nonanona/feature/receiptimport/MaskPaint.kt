package app.nonanona.feature.receiptimport

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.util.zip.InflaterInputStream
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.min

/**
 * 올릴 사본에 가림이 실제로 칠해졌는지 디코드한 픽셀로 본다(#129). 바이트·메타데이터는 보지 않는다.
 * 굽기와 같은 도형을 칠하는 순서대로 따라가, 마지막에 검정이어야 하는 픽셀만 본다. 래스터라이저마다 경계 픽셀이 달라
 * 도형 경계에서 [EDGE]픽셀 안쪽만 본다. iOS `MaskPaint`와 같은 규칙이다.
 */
object MaskPaint {
    private const val EDGE = 1.0
    private const val UNTOUCHED: Byte = 0
    private const val BLACK: Byte = 1
    private const val UNSURE: Byte = 2

    private class Polygon(
        val xs: DoubleArray,
        val ys: DoubleArray,
        val paint: Boolean,
    ) {
        val top = floor(ys.min() - EDGE).toInt()
        val bottom = ceil(ys.max() + EDGE).toInt()
        val left = floor(xs.min() - EDGE).toInt()
        val right = ceil(xs.max() + EDGE).toInt()

        /** 점에서 경계까지 거리. 안이면 양수. */
        fun depth(
            x: Double,
            y: Double,
        ): Double {
            var inside = false
            var nearest = Double.POSITIVE_INFINITY
            for (i in xs.indices) {
                val j = (i + 1) % xs.size
                val x0 = xs[i]
                val y0 = ys[i]
                val x1 = xs[j]
                val y1 = ys[j]
                if ((y0 > y) != (y1 > y) && x < (x1 - x0) * (y - y0) / (y1 - y0) + x0) inside = !inside
                nearest = min(nearest, segmentDistance(x, y, x0, y0, x1, y1))
            }
            return if (inside) nearest else -nearest
        }
    }

    /** 칠할 도형이 없으면 픽셀을 풀지 않고 참이다(가림 0곳인 장은 원본과 같은 픽셀이어도 된다). 칠할 것이 있는데 PNG를 풀지 못하면 거짓이다. */
    fun isPainted(
        png: ByteArray,
        shapes: (width: Int, height: Int) -> List<MaskShape>,
    ): Boolean {
        var polygons: List<Polygon> = emptyList()
        var rowState = ByteArray(0)
        return PngRows.read(png, { width, height ->
            polygons = shapes(width, height).map(::polygon)
            rowState = ByteArray(width)
            polygons.any { it.paint }
        }) { y, isBlack ->
            rowState.fill(UNTOUCHED)
            val cy = y + 0.5
            for (p in polygons) {
                if (y < p.top || y > p.bottom) continue
                for (x in maxOf(0, p.left)..minOf(rowState.size - 1, p.right)) {
                    val d = p.depth(x + 0.5, cy)
                    rowState[x] =
                        when {
                            p.paint && d >= EDGE -> BLACK
                            d > -EDGE && (!p.paint || rowState[x] != BLACK) -> UNSURE
                            else -> rowState[x]
                        }
                }
            }
            rowState.indices.all { x -> rowState[x] != BLACK || isBlack(x) }
        }
    }

    private fun polygon(shape: MaskShape): Polygon =
        when (shape) {
            is MaskShape.Rect -> {
                val (l, t, r, b) = listOf(shape.left, shape.top, shape.right, shape.bottom).map(Int::toDouble)
                Polygon(doubleArrayOf(l, r, r, l), doubleArrayOf(t, t, b, b), paint = true)
            }

            is MaskShape.Quad -> {
                Polygon(shape.xs.toDoubleArray(), shape.ys.toDoubleArray(), paint = true)
            }

            is MaskShape.Restore -> {
                polygon(shape.area).let { Polygon(it.xs, it.ys, paint = false) }
            }
        }

    private fun segmentDistance(
        x: Double,
        y: Double,
        x0: Double,
        y0: Double,
        x1: Double,
        y1: Double,
    ): Double {
        val dx = x1 - x0
        val dy = y1 - y0
        val length2 = dx * dx + dy * dy
        val t = if (length2 == 0.0) 0.0 else (((x - x0) * dx + (y - y0) * dy) / length2).coerceIn(0.0, 1.0)
        return hypot(x - (x0 + t * dx), y - (y0 + t * dy))
    }
}

/**
 * PNG를 한 행씩 푼다(사진 전체를 메모리에 펼치지 않는다). 8비트·비인터레이스의 회색·RGB·회색+알파·RGBA만 받는다.
 * 굽기가 쓰는 인코더(Android Skia, iOS ImageIO, 시험의 ImageIO)는 이 형식을 쓴다. 그 밖의 형식(팔레트, 인터레이스, 16비트,
 * 회색·RGB의 tRNS 투명색)은 거짓이다. tRNS를 무시하면 투명한 검정을 칠한 것으로 읽어 iOS 판정과 달라진다.
 */
internal object PngRows {
    /** [start]가 거짓이면(볼 행이 없으면) 픽셀을 풀지 않고 참이다. [row]가 거짓이면 멈추고 거짓이다. */
    fun read(
        png: ByteArray,
        start: (width: Int, height: Int) -> Boolean,
        row: (y: Int, isBlack: (x: Int) -> Boolean) -> Boolean,
    ): Boolean {
        val chunks = runCatching { PngChunks.chunks(png) }.getOrNull() ?: return false
        val header = chunks.firstOrNull { it.first == "IHDR" }?.second ?: return false
        val h = DataInputStream(ByteArrayInputStream(png, header.first + 8, 13))
        val width = h.readInt()
        val height = h.readInt()
        if (width <= 0 || height <= 0) return false
        if (!start(width, height)) return true
        val depth = h.readUnsignedByte()
        val channels =
            when (h.readUnsignedByte()) {
                0 -> 1
                2 -> 3
                4 -> 2
                6 -> 4
                else -> return false
            }
        h.readUnsignedByte()
        h.readUnsignedByte()
        val interlace = h.readUnsignedByte()
        if (depth != 8 || interlace != 0) return false
        if ((channels == 1 || channels == 3) && chunks.any { it.first == "tRNS" }) return false
        val idat = ByteArrayOutputStream()
        for ((name, range) in chunks) if (name == "IDAT") idat.write(png, range.first + 8, range.last - range.first + 1 - 12)
        val stride = width * channels
        var previous = ByteArray(stride)
        var current = ByteArray(stride)
        val black: (Int) -> Boolean = { x ->
            val i = x * channels
            when (channels) {
                1 -> current[i] == ZERO
                2 -> current[i] == ZERO && current[i + 1] == OPAQUE
                3 -> current[i] == ZERO && current[i + 1] == ZERO && current[i + 2] == ZERO
                else -> current[i] == ZERO && current[i + 1] == ZERO && current[i + 2] == ZERO && current[i + 3] == OPAQUE
            }
        }
        return runCatching {
            DataInputStream(InflaterInputStream(ByteArrayInputStream(idat.toByteArray()))).use { input ->
                for (y in 0 until height) {
                    val filter = input.readUnsignedByte()
                    input.readFully(current)
                    unfilter(filter, current, previous, channels)
                    if (!row(y, black)) return@use false
                    previous = current.also { current = previous }
                }
                true
            }
        }.getOrDefault(false)
    }

    private const val ZERO: Byte = 0
    private const val OPAQUE: Byte = -1

    private fun unfilter(
        filter: Int,
        row: ByteArray,
        above: ByteArray,
        bpp: Int,
    ) {
        for (i in row.indices) {
            val a = if (i >= bpp) row[i - bpp].toInt() and 255 else 0
            val b = above[i].toInt() and 255
            val c = if (i >= bpp) above[i - bpp].toInt() and 255 else 0
            val add =
                when (filter) {
                    0 -> 0
                    1 -> a
                    2 -> b
                    3 -> (a + b) / 2
                    4 -> paeth(a, b, c)
                    else -> throw IllegalArgumentException("filter $filter")
                }
            row[i] = ((row[i].toInt() and 255) + add).toByte()
        }
    }

    private fun paeth(
        a: Int,
        b: Int,
        c: Int,
    ): Int {
        val p = a + b - c
        val pa = abs(p - a)
        val pb = abs(p - b)
        val pc = abs(p - c)
        return if (pa <= pb && pa <= pc) {
            a
        } else if (pb <= pc) {
            b
        } else {
            c
        }
    }
}
