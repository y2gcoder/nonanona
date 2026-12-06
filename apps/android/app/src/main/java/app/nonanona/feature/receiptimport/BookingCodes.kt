package app.nonanona.feature.receiptimport

import kotlin.math.abs

/**
 * 예약·확인 코드 라벨 바로 뒤의 글자·영숫자 코드(#142). 규칙과 근거는 공통 가림 표(`apps/fixtures/masking/common-policy.json`의
 * `bookingCode`)에 있고 시험이 아래 목록이 그 표와 같은지 본다(iOS와 같다).
 */
internal object BookingCodes {
    val LABELS =
        listOf(
            "예약 번호",
            "예약 코드",
            "예약 확인 번호",
            "Booking reference",
            "Booking ref",
            "Booking code",
            "Confirmation code",
            "Reservation code",
            "PNR",
            "予約 番号",
            "予約 コード",
            "確認 番号",
        )
    const val CODE = "[A-Z0-9]{5,8}|[A-Z0-9]{2,3}(?: [A-Z0-9]{2,3}){1,3}"
    val STATUS = listOf("Confirmed", "예약 확정", "확정", "予約 確定", "確定")
    val STOPWORDS =
        setOf(
            "ABOVE",
            "ACTIVE",
            "BELOW",
            "CANCEL",
            "CHANGE",
            "CHECK",
            "DETAIL",
            "DETAILS",
            "EXPIRED",
            "ISSUED",
            "NUMBER",
            "OFFLINE",
            "ONLINE",
            "PENDING",
            "STATUS",
            "UNPAID",
        )

    /** 코드가 든 상자(라벨과 한 상자인 것 포함)와, 코드를 따로 읽은 상자의 짝 라벨 상자. */
    data class Found(
        val codes: Set<Int>,
        val labels: Set<Int>,
    )

    fun find(
        lines: List<OcrLine>,
        width: Int,
        height: Int,
    ): Found {
        val boxes = lines.map { LineGeometry.of(it, width, height) }
        val codes = mutableSetOf<Int>()
        val labels = mutableSetOf<Int>()
        for (label in boxes) {
            val text = SensitiveText.normalized(label.line.text)
            val inline = inBox.find(text)?.let { it.groupValues[1] }
            if (inline != null && isCode(inline)) {
                codes += label.line.id
                continue
            }
            if (!labelOnly.containsMatchIn(text)) continue
            val theta = label.ownAngle ?: 0.0
            val (top, bottom) = label.vRange(theta)
            val (_, right) = label.uRange(theta)
            val h = bottom - top
            val next =
                boxes
                    .filter { other ->
                        val (ot, ob) = other.vRange(theta)
                        other !== label && abs((ot + ob) / 2 - (top + bottom) / 2) <= 0.5 * maxOf(h, ob - ot) &&
                            other.uRange(theta).first >= right - 0.5 * h
                    }.minByOrNull { it.uRange(theta).first } ?: continue
            val value = codeOnly.find(SensitiveText.normalized(next.line.text))?.groupValues?.get(1) ?: continue
            if (!isCode(value)) continue
            codes += next.line.id
            labels += label.line.id
        }
        return Found(codes, labels - codes)
    }

    private fun words(phrases: List<String>) = phrases.joinToString("|") { it.split(" ").joinToString("[ \\t]*") }

    private val LABEL = "(?<![A-Za-z])(?i:${words(LABELS)})(?![A-Za-z])[ \\t]*[:：#.\\-]?[ \\t]*"
    private val VALUE = "($CODE)(?:[ \\t]+(?i:${words(STATUS)}))?[ \\t]*\\z"
    private val inBox = Regex("\\A[^0-9]*?$LABEL$VALUE")
    private val labelOnly = Regex("\\A[^0-9]*?$LABEL\\z")
    private val codeOnly = Regex("\\A[ \\t]*$VALUE")

    /** 공백을 뺀 길이 5~8자에 영문자가 있고, 띄어 쓴 꼴은 숫자도 있으며, 영문자만이면 [STOPWORDS]가 아니다. */
    private fun isCode(value: String): Boolean {
        val compact = value.filter { it != ' ' }
        val letters = compact.any { it.isLetter() }
        val digits = compact.any { it.isDigit() }
        return compact.length in 5..8 && letters && (digits || ' ' !in value) && (digits || compact !in STOPWORDS)
    }
}
