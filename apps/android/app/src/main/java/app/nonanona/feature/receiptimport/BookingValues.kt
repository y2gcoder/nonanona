package app.nonanona.feature.receiptimport

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot

/**
 * 예약번호 라벨 아래 1~2행에 따로 있는 예약번호 값(#74). 기존 가림 계산([MaskSelector], [Masking]의 후보·선택·띠·보존 상자)과
 * 따로 고르고 제안 줄에도 넣지 않는다. 그 결과 위에 값의 글자 상자와 작은 여백만 덧그린다. 남길 값을 덮지 않는 쪽을 우선해
 * 애매한 값은 고르지 않는다(iOS와 같다).
 */
internal object BookingValues {
    private const val NL = "(?<![A-Z])"
    private const val NR = "(?![A-Z])"
    private val label = Regex("예약\\s*번호|予約\\s*(?:番号|ID|コード|No)|$NL(?:RESERVATION|BOOKING)$NR", RegexOption.IGNORE_CASE)

    /** 값 왼쪽 같은 행에 있으면 그 필드의 값으로 보고 고르지 않는 다른 필드 라벨. */
    private val otherField =
        Regex(
            "수량|数量|個数|$NL(?:QTY|SKU|ITEM|CODE|TOTAL|AMOUNT|PRICE|FLIGHT)$NR|금액|金額|단가|単価|가격|価格|小計|소계|합계|合計|お会計|" +
                "결제\\s*수단|편명|便名|항공편|품목|品目|商品|코드|コード",
            RegexOption.IGNORE_CASE,
        )
    private val shape = Regex("(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*[0-9])[A-Z0-9]{5,8}")

    /** 통화 기호를 영문자로 읽은 금액(₩→W, ¥→Y): 영문자 하나 뒤 숫자뿐. */
    private val misreadAmount = Regex("[A-Z][0-9]+")

    /** 편명: 항공사 코드 2자(영문 2자, 영문+숫자) 뒤 숫자 1~4자. */
    private val flight = Regex("(?:[A-Z]{2}|[A-Z][0-9]|[0-9][A-Z])[0-9]{1,4}[A-Z]?")
    private val bookingHeading =
        Regex("(?:항공사\\s*)?예약\\s*번호|予約\\s*番号|(?:BOOKING|RESERVATION)\\s+(?:NUMBER|NO\\.?|REFERENCE|CODE)", RegexOption.IGNORE_CASE)
    private val flightHeading = Regex("편명|便名|FLIGHT(?:\\s+(?:NUMBER|NO\\.?))?", RegexOption.IGNORE_CASE)

    private val currencyAndMonths =
        listOf(
            "JPY",
            "KRW",
            "USD",
            "EUR",
            "CNY",
            "RMB",
            "TWD",
            "HKD",
            "GBP",
            "THB",
            "SGD",
            "AUD",
            "CAD",
            "VND",
            "PHP",
            "MYR",
            "IDR",
            "CHF",
            "JAN",
            "FEB",
            "MAR",
            "APR",
            "MAY",
            "JUN",
            "JUL",
            "AUG",
            "SEP",
            "OCT",
            "NOV",
            "DEC",
        )
    private val prefixes = listOf("SKU", "EAN", "ITEM", "ISBN")

    /** 예약번호 라벨의 방향 축으로 잰 라벨 아래 0.5~3줄 높이 안에서 라벨 폭과 겹치고, 같은 행 왼쪽에 다른 필드 라벨이 없는 값. */
    fun ids(
        lines: List<OcrLine>,
        width: Int,
        height: Int,
    ): Set<Int> {
        val boxes = lines.map { LineGeometry.of(it, width, height) }
        val found = mutableSetOf<Int>()
        for (label in boxes) {
            if (!isLabel(label.line.text)) continue
            val theta = label.ownAngle ?: 0.0
            val (top, bottom) = label.vRange(theta)
            val (left, right) = label.uRange(theta)
            val h = maxOf(bottom - top, 1.0)
            for (token in boxes) {
                if (token === label || !isValue(token.line.text)) continue
                val (t, b) = token.vRange(theta)
                val (l, r) = token.uRange(theta)
                val offset = (t + b) / 2 - (top + bottom) / 2
                if (offset <= 0.5 * h || offset > 3 * h || minOf(r, right) <= maxOf(l, left)) continue
                val besideField =
                    boxes.any { other ->
                        val (ot, ob) = other.vRange(theta)
                        other !== token && otherField.containsMatchIn(other.line.text) &&
                            abs((ot + ob) / 2 - (t + b) / 2) <= 0.5 * maxOf(b - t, ob - ot) &&
                            other.uRange(theta).second <= l + 0.5 * (b - t)
                    }
                if (!besideField) found += token.line.id
            }
        }
        return found
    }

    /**
     * 덧그릴 도형. 값의 글자 사각형에 여백(글자 높이의 0.2배, 최소 2px)을 더한다. 기울지 않은 값은 여백 상자에서 보존 상자([kept])를 뺀
     * 사각형들이고, 1° 이상 기운 값은 글자 사각형을 변 방향으로 넓힌 사각형이 보존 상자와 겹치지 않을 때만 여백을 둔다.
     * main의 도형은 건드리지 않으므로 main이 칠한 픽셀은 그대로다(iOS와 같다).
     */
    fun overlay(
        lines: List<OcrLine>,
        kept: Set<Int>,
        width: Int,
        height: Int,
    ): List<MaskShape> {
        val values = ids(lines, width, height)
        val holes = lines.filter { it.id in kept && it.id !in values }.map { pixelBox(LineGeometry.of(it, width, height)) }
        return lines.filter { it.id in values }.flatMap { line ->
            val g = LineGeometry.of(line, width, height)
            val pad = maxOf(2.0, line.height * height * 0.2)
            val angle = atan2(g.ys[1] - g.ys[0] + g.ys[2] - g.ys[3], g.xs[1] - g.xs[0] + g.xs[2] - g.xs[3])
            if (abs(angle * 180 / PI) >= 1) {
                val (xs, ys) = widened(g.xs, g.ys, pad)
                val bounds =
                    MaskShape.Rect(floor(xs.min()).toInt(), floor(ys.min()).toInt(), ceil(xs.max()).toInt(), ceil(ys.max()).toInt())
                val touches = holes.any { subtract(bounds, it) != listOf(bounds) }
                return@flatMap listOf(if (touches) MaskShape.Quad(g.xs.toList(), g.ys.toList()) else MaskShape.Quad(xs, ys))
            }
            val padded =
                MaskShape.Rect(
                    floor(line.x * width - pad).toInt().coerceAtLeast(0),
                    floor(line.y * height - pad).toInt().coerceAtLeast(0),
                    ceil((line.x + line.width) * width + pad).toInt().coerceAtMost(width),
                    ceil((line.y + line.height) * height + pad).toInt().coerceAtMost(height),
                )
            val margin = holes.fold(listOf(padded)) { rects, hole -> rects.flatMap { subtract(it, hole) } }
            listOf(MaskShape.Quad(g.xs.toList(), g.ys.toList())) + margin
        }
    }

    /** 네 점(왼위, 오위, 오아래, 왼아래)을 각 변 방향으로 [pad]만큼 밖으로 민 사각형(iOS `widened`와 같다). */
    private fun widened(
        xs: DoubleArray,
        ys: DoubleArray,
        pad: Double,
    ): Pair<List<Double>, List<Double>> {
        val neighbors = listOf(1 to 3, 0 to 2, 3 to 1, 2 to 0)
        val points =
            neighbors.mapIndexed { i, (side, vertical) ->
                fun away(o: Int): Pair<Double, Double> {
                    val dx = xs[i] - xs[o]
                    val dy = ys[i] - ys[o]
                    val length = maxOf(hypot(dx, dy), 1e-9)
                    return dx / length * pad to dy / length * pad
                }
                val (ax, ay) = away(side)
                val (bx, by) = away(vertical)
                (xs[i] + ax + bx) to (ys[i] + ay + by)
            }
        return points.map { it.first } to points.map { it.second }
    }

    private fun pixelBox(g: LineGeometry) =
        MaskShape.Rect(floor(g.xs.min()).toInt(), floor(g.ys.min()).toInt(), ceil(g.xs.max()).toInt(), ceil(g.ys.max()).toInt())

    /** [rect]에서 [hole]과 겹치는 부분을 뺀 나머지(위·아래·왼쪽·오른쪽 최대 네 조각, iOS `PixelRect.subtracting`과 같다). */
    internal fun subtract(
        rect: MaskShape.Rect,
        hole: MaskShape.Rect,
    ): List<MaskShape.Rect> {
        val l = maxOf(rect.left, hole.left)
        val t = maxOf(rect.top, hole.top)
        val r = minOf(rect.right, hole.right)
        val b = minOf(rect.bottom, hole.bottom)
        if (l >= r || t >= b) return listOf(rect)
        return listOf(
            MaskShape.Rect(rect.left, rect.top, rect.right, t),
            MaskShape.Rect(rect.left, b, rect.right, rect.bottom),
            MaskShape.Rect(rect.left, t, l, b),
            MaskShape.Rect(r, t, rect.right, b),
        ).filter { it.left < it.right && it.top < it.bottom }
    }

    fun isLabel(text: String): Boolean =
        if (SensitiveText.isLabel(text)) {
            label.containsMatchIn(SensitiveText.normalized(text))
        } else {
            SensitiveText.isWeakStandaloneLabel(text) &&
                SensitiveText.normalized(text).trim(' ', ':', '：', '.', '#', '-').endsWith("번호")
        }

    /**
     * 예약번호 모양: 공백·탭을 뺀 영문 대문자·숫자 5~8자에 영문자와 숫자가 모두 있다(전체 일치라 끝 줄바꿈도 안 된다). 다음은 아니다:
     * 가격·합계·날짜 보존 판정에 걸리는 글자(`TOTAL 120`), 공백으로 나뉜 영문 낱말과 숫자, 통화 기호를 영문자로 읽은 금액(`W265100`),
     * 통화 코드·월 이름이 든 것, 편명 모양, 품목 코드 접두어.
     */
    fun isValue(text: String): Boolean {
        val normalized = SensitiveText.normalized(text)
        val words = normalized.split(' ', '\t').filter { it.isNotEmpty() }
        val wordAndNumber =
            words.size > 1 && words.any { w -> w.length >= 2 && w.all { it.isLetter() } } && words.any { w -> w.all { it.isDigit() } }
        val value = normalized.filterNot { it == ' ' || it == '\t' }
        return !SensitiveText.hasPriceOrDate(text) && !wordAndNumber && shape.matches(value) && !flight.matches(value) &&
            !misreadAmount.matches(value) && currencyAndMonths.none { it in value } && prefixes.none { value.startsWith(it) }
    }

    fun isBookingHeading(text: String) = bookingHeading.matches(headingText(text))

    fun isFlightHeading(text: String) = flightHeading.matches(headingText(text))

    fun isFlightValue(text: String) = flight.matches(SensitiveText.normalized(text).trim())

    private fun headingText(text: String) =
        SensitiveText
            .normalized(text)
            .trim()
            .trimEnd(':')
            .trimEnd()
}
