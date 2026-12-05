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
        val (width, height) = PngRows.size(png) ?: return false
        val polygons = shapes(width, height).map(::polygon)
        if (polygons.none { it.paint }) return true
        val rows = PngRows.open(png) ?: return false
        val rowState = ByteArray(width)
        for (y in 0 until height) {
            if (!rows.next()) return false
            rowState.fill(UNTOUCHED)
            val cy = y + 0.5
            for (p in polygons) {
                if (y < p.top || y > p.bottom) continue
                for (x in maxOf(0, p.left)..minOf(width - 1, p.right)) {
                    val d = p.depth(x + 0.5, cy)
                    rowState[x] =
                        when {
                            p.paint && d >= EDGE -> BLACK
                            d > -EDGE && (!p.paint || rowState[x] != BLACK) -> UNSURE
                            else -> rowState[x]
                        }
                }
            }
            if (!rowState.indices.all { x -> rowState[x] != BLACK || rows.isBlack(x) }) return false
        }
        return true
    }

    /**
     * 가림 검증 표시 없이 저장된 이전 확인분(#129)의 사본이 [reference](같은 원본을 지금 규칙으로 가림 없이 구운 PNG)와 픽셀까지 같은지 본다.
     * 크기가 같고 두 PNG의 모든 행이 끝까지 풀려 픽셀마다 같을 때만 참이다. 형식은 달라도 된다(불투명 RGB와 RGBA는 같은 픽셀, iOS와 같은 판정).
     * 크기가 다르거나 어느 쪽이든 풀지 못하면 같다고 할 수 없어 거짓이다.
     */
    fun samePixels(
        reference: ByteArray,
        copy: ByteArray,
    ): Boolean {
        val size = PngRows.size(copy) ?: return false
        if (PngRows.size(reference) != size) return false
        val before = PngRows.open(reference) ?: return false
        val after = PngRows.open(copy) ?: return false
        repeat(size.second) { if (!before.next() || !after.next() || !before.sameRow(after)) return false }
        return true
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
 * 회색·RGB의 tRNS 투명색)은 열지 않는다. tRNS를 무시하면 투명한 검정을 칠한 것으로 읽어 iOS 판정과 달라진다.
 */
internal class PngRows private constructor(
    width: Int,
    private val channels: Int,
    private val input: DataInputStream,
) {
    private var previous = ByteArray(width * channels)
    private var current = ByteArray(width * channels)

    /** 다음 행을 푼다. 데이터가 모자라거나 깨졌으면 거짓이다. */
    fun next(): Boolean {
        previous = current.also { current = previous }
        return runCatching {
            val filter = input.readUnsignedByte()
            input.readFully(current)
            unfilter(filter, current, previous, channels)
        }.isSuccess
    }

    /** 지금 행이 [other]의 지금 행과 픽셀마다 같은지. 회색·RGB는 불투명으로 보고 RGBA와 비교한다. */
    fun sameRow(other: PngRows): Boolean {
        if (channels == other.channels) return current.contentEquals(other.current)
        val width = current.size / channels
        return width == other.current.size / other.channels && (0 until width).all { argb(it) == other.argb(it) }
    }

    private fun argb(x: Int): Int {
        val i = x * channels

        fun at(k: Int) = current[i + k].toInt() and 255
        return when (channels) {
            1 -> (255 shl 24) or (at(0) * 0x010101)
            2 -> (at(1) shl 24) or (at(0) * 0x010101)
            3 -> (255 shl 24) or (at(0) shl 16) or (at(1) shl 8) or at(2)
            else -> (at(3) shl 24) or (at(0) shl 16) or (at(1) shl 8) or at(2)
        }
    }

    /** 지금 행의 [x] 픽셀이 불투명 검정인지. */
    fun isBlack(x: Int): Boolean {
        val i = x * channels
        return when (channels) {
            1 -> current[i] == ZERO
            2 -> current[i] == ZERO && current[i + 1] == OPAQUE
            3 -> current[i] == ZERO && current[i + 1] == ZERO && current[i + 2] == ZERO
            else -> current[i] == ZERO && current[i + 1] == ZERO && current[i + 2] == ZERO && current[i + 3] == OPAQUE
        }
    }

    companion object {
        /** IHDR의 너비·높이. 풀 수 있는 형식인지는 보지 않는다. */
        fun size(png: ByteArray): Pair<Int, Int>? {
            val header = runCatching { PngChunks.chunks(png) }.getOrNull()?.firstOrNull { it.first == "IHDR" }?.second ?: return null
            val h = DataInputStream(ByteArrayInputStream(png, header.first + 8, 13))
            return (h.readInt() to h.readInt()).takeIf { it.first > 0 && it.second > 0 }
        }

        fun open(png: ByteArray): PngRows? {
            val chunks = runCatching { PngChunks.chunks(png) }.getOrNull() ?: return null
            val header = chunks.firstOrNull { it.first == "IHDR" }?.second ?: return null
            val h = DataInputStream(ByteArrayInputStream(png, header.first + 8, 13))
            val width = h.readInt()
            h.readInt()
            val depth = h.readUnsignedByte()
            val channels =
                when (h.readUnsignedByte()) {
                    0 -> 1
                    2 -> 3
                    4 -> 2
                    6 -> 4
                    else -> return null
                }
            h.readUnsignedByte()
            h.readUnsignedByte()
            val interlace = h.readUnsignedByte()
            if (width <= 0 || depth != 8 || interlace != 0) return null
            if ((channels == 1 || channels == 3) && chunks.any { it.first == "tRNS" }) return null
            val idat = ByteArrayOutputStream()
            for ((name, range) in chunks) if (name == "IDAT") idat.write(png, range.first + 8, range.last - range.first + 1 - 12)
            return PngRows(width, channels, DataInputStream(InflaterInputStream(ByteArrayInputStream(idat.toByteArray()))))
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
}
