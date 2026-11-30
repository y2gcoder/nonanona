package app.nonanona.feature.receiptimport

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor

/**
 * 예약번호 라벨 아래 1~2행에 따로 있는 예약번호 값(#74). 기존 가림 계산([MaskSelector], [Masking]의 띠·보존 상자)과 따로 고르고,
 * 그 결과 위에 값의 글자 상자만 덧그린다. 남길 값을 덮지 않는 쪽을 우선해 애매한 값은 고르지 않는다(iOS와 같다).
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
    private val shape = Regex("(?=.*[A-Z])(?=.*[0-9])[A-Z0-9]{5,8}")

    /** 편명: 항공사 코드 2자(영문 2자, 영문+숫자) 뒤 숫자 1~4자. */
    private val flight = Regex("(?:[A-Z]{2}|[A-Z][0-9]|[0-9][A-Z])[0-9]{1,4}[A-Z]?")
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

    /** 값 글자 상자에 작은 여백(글자 높이의 0.2배, 최소 2px)을 더한 사각형. */
    fun cover(
        line: OcrLine,
        width: Int,
        height: Int,
    ): MaskShape {
        val pad = maxOf(2.0, line.height * height * 0.2)
        return MaskShape.Rect(
            floor(line.x * width - pad).toInt().coerceIn(0, width),
            floor(line.y * height - pad).toInt().coerceIn(0, height),
            ceil((line.x + line.width) * width + pad).toInt().coerceIn(0, width),
            ceil((line.y + line.height) * height + pad).toInt().coerceIn(0, height),
        )
    }

    fun isLabel(text: String): Boolean =
        if (SensitiveText.isLabel(text)) {
            label.containsMatchIn(SensitiveText.normalized(text))
        } else {
            SensitiveText.isWeakStandaloneLabel(text) &&
                SensitiveText.normalized(text).trim(' ', ':', '：', '.', '#', '-').endsWith("번호")
        }

    /** 예약번호 모양: 공백·탭을 뺀 영문 대문자·숫자 5~8자에 영문자와 숫자가 모두 있다. 통화 코드·월 이름이 든 것, 편명 모양, 품목 코드 접두어는 아니다. */
    fun isValue(text: String): Boolean {
        val value = SensitiveText.normalized(text).filterNot { it == ' ' || it == '\t' }
        return shape.matches(value) && !flight.matches(value) &&
            currencyAndMonths.none { it in value } && prefixes.none { value.startsWith(it) }
    }
}
