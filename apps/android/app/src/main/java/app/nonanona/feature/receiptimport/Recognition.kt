package app.nonanona.feature.receiptimport

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.math.abs

/** OCR 한 줄. 좌표는 0~1로 정규화한 왼쪽 위 기준이다. */
data class OcrLine(
    val id: Int,
    val text: String,
    val x: Double,
    val y: Double,
    val width: Double,
    val height: Double,
    /**
     * 기울어진 글자 상자의 네 모서리(왼위, 오위, 오아래, 왼아래) x, y 8개, 0~1. 엔진이 주지 않으면 null(축 정렬 상자만).
     * 가림 띠를 줄 방향으로 굽고, 같은 기울기 행의 번호 조각을 묶는 데 쓴다.
     */
    val corners: List<Double>? = null,
    /**
     * 가격·날짜가 섞인 줄에서 민감 번호 부분만의 상자(왼, 위, 오, 아래; 0~1). ML Kit `Line.elements`(낱말 상자)로 나눌 수 있을 때만
     * 있다([NumberSpan]). 있으면 그 부분만 덮고 섞인 줄 안내를 하지 않는다.
     */
    val numberBox: List<Double>? = null,
    /** 엔진이 준 줄 신뢰도(0~1). 언어 선택([OcrLanguageChoice])에 쓴다. 예전 제안 파일에는 없다(null). */
    val confidence: Double? = null,
)

data class OcrResult(
    val pixelWidth: Int,
    val pixelHeight: Int,
    val lines: List<OcrLine>,
    /** 줄 상자 안에서 잰 흐림·대비(줄 중앙값). 엔진이 재지 않으면 null. */
    val quality: PhotoQuality? = null,
    /** 줄마다 잰 흐림·대비(줄 id → 값). 제안을 만들 때 가림 후보 줄의 값을 보려고 둔다. 제안 파일에는 저장하지 않는다. */
    val lineQuality: Map<Int, PhotoQuality> = emptyMap(),
)

/** 기기 안에서만 쓰는 사진 분석 결과. OCR 전문을 담으므로 기기 밖으로 나가는 타입이 아니다. */
data class OcrProposal(
    val ocr: OcrResult,
    val fields: AllowedReceiptFields,
    val suggestedMaskLineIds: List<Int>,
    /** 자동 가림이 불확실한지(가림 확인 필요). 예전 제안 파일에는 없어 [MaskDoubt.Outdated]로 읽는다. */
    val maskCheck: MaskCheck = MaskCheck(),
    /** 행 보정 뒤에만 연결된 합계는 원본에서 확인하도록 안내한다. */
    val needsTotalReview: Boolean = false,
) {
    fun toJson(): String =
        JSONObject()
            .put("pixelWidth", ocr.pixelWidth)
            .put("pixelHeight", ocr.pixelHeight)
            .put(
                "lines",
                JSONArray(
                    ocr.lines.map {
                        JSONObject()
                            .put("id", it.id)
                            .put("text", it.text)
                            .put("x", it.x)
                            .put("y", it.y)
                            .put("width", it.width)
                            .put("height", it.height)
                            .put("corners", it.corners?.let(::JSONArray) ?: JSONObject.NULL)
                            .put("numberBox", it.numberBox?.let(::JSONArray) ?: JSONObject.NULL)
                            .put("confidence", it.confidence ?: JSONObject.NULL)
                    },
                ),
            ).put("fields", fields.toJson())
            .put("suggestedMaskLineIds", JSONArray(suggestedMaskLineIds))
            .put("maskCheck", maskCheck.toJson())
            .put("needsTotalReview", needsTotalReview)
            .toString()

    companion object {
        fun fromJson(text: String): OcrProposal {
            val o = JSONObject(text)
            val lines = o.getJSONArray("lines")
            val masks = o.getJSONArray("suggestedMaskLineIds")
            return OcrProposal(
                OcrResult(
                    o.getInt("pixelWidth"),
                    o.getInt("pixelHeight"),
                    (0 until lines.length()).map { i ->
                        lines.getJSONObject(i).let {
                            OcrLine(
                                it.getInt("id"),
                                it.getString("text"),
                                it.getDouble("x"),
                                it.getDouble("y"),
                                it.getDouble("width"),
                                it.getDouble("height"),
                                it.optJSONArray("corners")?.let { c -> (0 until c.length()).map(c::getDouble) },
                                it.optJSONArray("numberBox")?.let { c -> (0 until c.length()).map(c::getDouble) },
                                if (it.isNull("confidence")) null else it.getDouble("confidence"),
                            )
                        }
                    },
                ),
                AllowedReceiptFields.fromJson(o.getJSONObject("fields")),
                (0 until masks.length()).map { masks.getInt(it) },
                // 예전 형식(가림 확인 판정 전)의 제안은 확인 필요로 연다. 가림 좌표는 굽을 때 지금 디코딩 크기로 투영한다.
                o.optJSONObject("maskCheck")?.let(MaskCheck::fromJson) ?: MaskCheck(setOf(MaskDoubt.Outdated)),
                o.optBoolean("needsTotalReview"),
            )
        }
    }
}

/** 사진 한 장을 읽는다. 처리기의 작업 스레드에서 블로킹으로 부른다. 실패는 [ProcessingException]. */
fun interface ReceiptRecognizer {
    fun recognize(file: File): OcrResult
}

/**
 * OCR 줄에서 날짜·합계·통화·가게와 가림 후보를 고른다(native-batch-import 실험에서 옮김). 합계 낱말·통화·날짜 규칙은 iOS
 * `ProposalBuilder`와 같고, 두 앱의 시험이 같은 표(`apps/fixtures/korean/proposal-fields.json`)를 읽는다.
 */
object ProposalBuilder {
    /** 공백은 유니코드 White_Space 25자로 직접 정한다. 플랫폼 `\s`는 두 앱에서 범위가 달라 같은 입력의 날짜가 갈렸다(ADR-0013). */
    private const val WS = "[\\t\\n\\u000B\\f\\r \\u0085\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000]"
    private val datePattern = Regex("([0-9]{4})$WS*[-/.年년]$WS*([0-9]{1,2})$WS*[-/.月월]$WS*([0-9]{1,2})")
    private val digitGap = Regex("(?<=[0-9])$WS+(?=[0-9])")

    /** 결제일 라벨 바로 뒤나 값 상자 맨 앞의 날짜 앞에 올 수 있는 글자: 공백, 구분 부호, 괄호, `DATE`. */
    private const val DATE_LEAD = "^(?:$WS|[:：.\\-–—(（\\[])*(?:DATE)?(?:$WS|[:：.\\-–—(（\\[])*"
    private val leadingFullDate = Regex(DATE_LEAD + datePattern.pattern + "(?![0-9])", RegexOption.IGNORE_CASE)

    /**
     * 카드 전표의 두 자리 연도(`26年11月15日`, `26/11/15`). 결제일 라벨 바로 뒤나 값 상자 맨 앞에 있을 때만 20YY로 읽는다. 숫자 사이
     * 공백을 접지 않고 끝 뒤에 숫자가 이어지면 받지 않아, 뒤의 시각(`26/11/1 20:55`)이나 전표 번호(`26/11/1507`)를 삼키지 않는다.
     */
    private val shortYearDate =
        Regex(
            "$DATE_LEAD([0-9]{2})$WS*[年/]$WS*([0-9]{1,2})$WS*[月/]$WS*([0-9]{1,2})(?![0-9/])",
            RegexOption.IGNORE_CASE,
        )

    /** main의 합계 낱말. 한국어 결제 화면의 "총 결제 금액"·"결제금액"과 영수증의 "합계"를 포함한다(ADR-0013). */
    private const val TOTAL = "合計|お会計|支払額|決済金額|total|합계|결제$WS*금액|총$WS*금액"

    /** 결제 캡처의 합계 낱말(`총액`·`총요금`). [TOTAL]로 합계를 찾지 못했을 때만 쓴다. */
    private const val CAPTURE_TOTAL = "총액|총$WS*요금"

    /**
     * 약한 합계 라벨: 카드 전표·교통카드 영수증의 줄 맨 앞 `金額`(품목표 머리 `品名 数量 金額`, `上記金額`·`返金額`은 아니다). 앞의 두 낱말로
     * 찾지 못했을 때만 쓴다. 숙박 앱의 `지금 결제`는 `지금 결제: 10,000원 할인` 같은 할인 문구와 가를 수 없어 합계 낱말로 쓰지 않는다.
     */
    private const val WEAK_TOTAL = "^(?:$WS|\\p{P})*金$WS*額(?!\\p{L})"

    /** 할인·쿠폰·포인트 맥락. 이 낱말이 있는 줄의 [CAPTURE_TOTAL]·[WEAK_TOTAL]은 합계 라벨이 아니다(`쿠폰 할인 총액 5,000원`). */
    private val discount = Regex("할인|쿠폰|포인트|적립|割引|値引|クーポン|ポイント")
    private val addedLabels = Regex("$CAPTURE_TOTAL|金$WS*額")

    /** 민감 번호 라벨. 같은 상자에서 이 라벨 뒤에 붙은 숫자, 같은 행에서 이 라벨 상자 바로 오른쪽 숫자는 합계 후보가 아니다. */
    private val sensitiveLabel =
        Regex(
            "(?:승인|카드|회원|예약|전화)$WS*번호|(?:承認|カード|会員|予約)$WS*(?:番号|No)|電話番号|(?<![A-Za-z])TEL(?![A-Za-z])",
            RegexOption.IGNORE_CASE,
        )

    /** 소계 줄은 합계로 보지 않는다. */
    private val subtotal = Regex("小計|소계")

    /**
     * 세금·점수 문구와 그 값(`税額合計 ¥49`, `内消費税等 ¥19`, `合計税抜 ¥7,330`, `合計点数 8点`). 줄에서 지운 나머지로 합계를 찾는다.
     * 문구 뒤에서 지우는 것은 글자가 아닌 것과 숫자 하나뿐이라, 세액이 빈 `内消費税 — 合計 ¥1,100`의 합계는 남는다.
     */
    private val taxOrCount =
        Regex("(?:税額$WS*合計|内$WS*消費税等?(?:$WS*合計)?|合計$WS*税抜|合計$WS*点数)[^0-9)）\\p{L}]*(?:[0-9][0-9,，.]*$WS*(?:円|点)?)?")

    fun make(ocr: OcrResult): OcrProposal {
        if (ocr.lines.isEmpty()) throw ProcessingException(ProcessingFailure.Unreadable)
        val rows = ProposalRows(ocr)
        val total = total(rows) ?: throw ProcessingException(ProcessingFailure.MissingTotal)
        val date = date(rows) ?: throw ProcessingException(ProcessingFailure.MissingDate)
        // 민감 라벨 줄과 같은 기울기 행·다음 행의 번호 조각, 라벨 없는 번호 형식(MaskCheck.kt).
        val selection = MaskSelector.select(ocr)
        val skew = selection.skew?.let(MaskSelector::degrees)
        val spread = selection.spread?.let(MaskSelector::degrees)
        val sensitive = PhotoQuality.worst(ocr.lines, selection.lineIds, ocr.lineQuality)
        val doubts =
            MaskCheck.photoDoubts(skew, spread, ocr.quality, sensitive) +
                (if (selection.unpairedLabel) setOf(MaskDoubt.UnpairedLabel) else emptySet()) +
                (if (selection.mixed) setOf(MaskDoubt.MixedLine) else emptySet())
        return OcrProposal(
            ocr,
            AllowedReceiptFields(
                date,
                total.amount,
                currency(total.text, ocr.lines.map { it.text }),
                ocr.lines
                    .first()
                    .text
                    .trim(),
            ),
            selection.lineIds,
            MaskCheck(doubts, skew, ocr.quality, spread, sensitive),
            needsTotalReview = total.needsReview,
        )
    }

    /** 결제일 라벨(결제일·결제일시·결제 일자, 라벨 끝을 확인해 `결제 일정`은 아니다). 숙소 화면의 체크인처럼 앞에 나오는 다른 날짜보다 우선한다. */
    private val paymentDateLabel = Regex("결제$WS*(?:일시|일자|일)(?![가-힣])")

    /**
     * 카드 전표의 결제일 라벨 `ご利用日`(`ご利用日時`). 두 자리 연도 날짜에만 쓴다. 네 자리 연도는 main처럼 위에서부터 첫 날짜를 쓴다(숙박
     * 영수증의 `ご利用日`은 이용일이다). 뒤에 가나·한자가 이어지면(`ご利用日の変更期限`) 다른 필드다.
     */
    private val slipDateLabel =
        Regex("ご利用日時?(?![\\u3041-\\u3096\\u30A1-\\u30FA\\u30FC-\\u30FF\\u3400-\\u4DBF\\u4E00-\\u9FFF])")

    /**
     * 지출 날짜. 결제일 라벨 바로 뒤의 날짜, 그 줄의 다른 날짜, 같은 행 오른쪽 상자의 날짜(가까운 순), 보정 좌표의 같은 행 순이다. 다음은
     * `ご利用日` 뒤나 그 행의 두 자리 연도 날짜, 마지막은 위에서부터 첫 날짜다. 라벨 높이 안쪽으로 엇갈린 오른쪽 상자(카드 전표는 값을 라벨보다
     * 반 줄쯤 낮게 찍는다)는 두 자리 연도 날짜만 받는다. main이 날짜를 찾던 입력에서는 결과가 바뀌지 않게 하기 위해서다.
     */
    private fun date(rows: ProposalRows): String? {
        val labels = rows.lines.filter { paymentDateLabel.containsMatchIn(it.text) }
        val valueBox = { line: OcrLine -> leadingDate(line.text) ?: isoDate(line.text) }
        for (line in labels) {
            leadingDate(after(paymentDateLabel, line.text))?.let { return it }
            isoDate(line.text)?.let { return it }
            rows
                .observedRightOf(line)
                .sortedBy { it.x }
                .firstNotNullOfOrNull(valueBox)
                ?.let { return it }
            rows.staggeredRightOf(line).firstNotNullOfOrNull { shortYear(it.text) }?.let { return it }
        }
        rows.correctedValue(labels, valueBox)?.let { return it }
        val slips = rows.lines.filter { slipDateLabel.containsMatchIn(it.text) }
        for (line in slips) {
            shortYear(after(slipDateLabel, line.text))?.let { return it }
            rows
                .observedRightOf(line)
                .sortedBy { it.x }
                .firstNotNullOfOrNull { shortYear(it.text) }
                ?.let { return it }
            rows.staggeredRightOf(line).firstNotNullOfOrNull { shortYear(it.text) }?.let { return it }
        }
        return rows.correctedValue(slips) { shortYear(it.text) } ?: rows.lines.firstNotNullOfOrNull { isoDate(it.text) }
    }

    private fun after(
        label: Regex,
        text: String,
    ) = text.substring(label.find(text)!!.range.last + 1)

    fun isoDate(text: String): String? {
        // 실제 OCR 잡음(ML Kit에서 관찰): "2026-1 1-07" → 숫자 사이 공백을 붙인다.
        val (y, mo, d) = datePattern.find(text.replace(digitGap, ""))?.destructured ?: return null
        return validDate(y.toInt(), mo.toInt(), d.toInt())
    }

    /**
     * 글 맨 앞의 날짜(네 자리 연도, 없으면 두 자리 연도). 네 자리 연도는 그대로인 글, 날짜 안의 공백을 접은 글(`2026-1 1-07`) 순으로 보고
     * 유효한 첫 후보를 쓴다. 일 뒤에 숫자가 이어지면 받지 않는다. 접은 글을 먼저 보면 `2026/11/1 2:55`가 `2026/11/12:55`가 되어 시각을
     * 일로 읽는다.
     */
    private fun leadingDate(text: String): String? =
        sequenceOf(text, text.replace(digitGap, ""))
            .mapNotNull { leadingFullDate.find(it)?.destructured }
            .firstNotNullOfOrNull { (y, mo, d) -> validDate(y.toInt(), mo.toInt(), d.toInt()) }
            ?: shortYear(text)

    private fun shortYear(text: String): String? {
        val (y, mo, d) = shortYearDate.find(text)?.destructured ?: return null
        return validDate(2000 + y.toInt(), mo.toInt(), d.toInt())
    }

    private fun validDate(
        y: Int,
        mo: Int,
        d: Int,
    ): String? = if (mo in 1..12 && d in 1..31) "%04d-%02d-%02d".format(y, mo, d) else null

    /** 합계 금액과 그 금액을 읽은 글자(통화 판정용). */
    private data class Total(
        val amount: Long,
        val text: String,
        val needsReview: Boolean = false,
    )

    // 뒤에 `点`이 붙은 수(`2点`)는 점수라 금액이 아니다. 라벨과 금액 사이의 점수(`合計(2点) ¥1,200`)는 건너뛴다.
    private const val AMOUNT = "([0-9][0-9,，.]*)(?![0-9,，.]*$WS*点)"
    private const val SKIP = "(?:[^0-9]|[0-9][0-9,，.]*$WS*点)*?"
    private val firstNumber = Regex(AMOUNT)

    // 보정으로 추가하는 후보는 금액 한 상자다. 날짜나 다른 라벨에서 숫자만 떼지 않는다.
    private val amountBox =
        Regex("^$WS*(?:[¥￥₩W\\\\]|JPY|KRW)?$WS*[0-9][0-9,，.]*$WS*(?:円|원|JPY|KRW)?$WS*$", RegexOption.IGNORE_CASE)

    /**
     * main의 낱말([TOTAL]), 결제 캡처 낱말([CAPTURE_TOTAL]), 약한 라벨([WEAK_TOTAL]) 순으로 찾는다. 쉼표 뒤 자릿수가 3이 아닌 금액
     * (`¥4,8080`, OCR 오독)은 먼저 건너뛰고, 그런 금액밖에 없을 때만 main처럼 쓴다.
     */
    private fun total(rows: ProposalRows): Total? = labeledTotal(rows, strict = true) ?: labeledTotal(rows, strict = false)

    private fun labeledTotal(
        rows: ProposalRows,
        strict: Boolean,
    ): Total? =
        sequenceOf(TOTAL, CAPTURE_TOTAL, WEAK_TOTAL).firstNotNullOfOrNull { keyword ->
            labeledTotal(rows, keyword, strict)
        }

    private fun labeledTotal(
        rows: ProposalRows,
        keyword: String,
        strict: Boolean,
    ): Total? {
        val label = Regex(keyword, RegexOption.IGNORE_CASE)
        val labeledNumber = Regex("(?:$keyword)$SKIP$AMOUNT", RegexOption.IGNORE_CASE)
        val labels = rows.lines.filter { label.containsMatchIn(cleaned(it.text)) && !subtotal.containsMatchIn(it.text) }

        // 민감 번호 라벨에 붙은 숫자(같은 상자에서 라벨과 숫자 사이, 같은 행 왼쪽 라벨 상자)는 그 번호라 합계가 아니다.
        fun candidate(
            match: MatchResult,
            text: String,
            box: OcrLine,
            from: Int,
        ): Total? {
            val token = match.groups[1]!!
            if (strict && !isWellFormed(token.value)) return null
            if (sensitiveLabel.containsMatchIn(text.substring(from, token.range.first)) || rows.followsSensitiveLabel(box)) return null
            return token.value
                .filter { it in '0'..'9' }
                .toLongOrNull()
                ?.let { Total(it, text) }
        }
        for (line in labels) {
            val text = cleaned(line.text)
            labeledNumber.find(text)?.let { candidate(it, text, line, it.range.first) }?.let { return it }
            rows
                .observedRightOf(line)
                .firstNotNullOfOrNull { other -> firstNumber.find(other.text)?.let { candidate(it, other.text, other, 0) } }
                ?.let { return it }
        }
        return rows.correctedValue(labels) { other ->
            if (!amountBox.matches(other.text) || isoDate(other.text) != null) return@correctedValue null
            firstNumber.find(other.text)?.let { candidate(it, other.text, other, 0)?.copy(needsReview = true) }
        }
    }

    /** 세금·점수 문구를 지우고, 할인 맥락이 있으면 결제 캡처 낱말과 `金額`도 지운 글. */
    private fun cleaned(text: String): String {
        val withoutTax = text.replace(taxOrCount, " ")
        return if (discount.containsMatchIn(withoutTax)) withoutTax.replace(addedLabels, " ") else withoutTax
    }

    /** 쉼표 뒤 자릿수가 3이 아닌 금액(`¥4,8080`)인지 본다. 끝에 붙은 구분 부호(`3,`)는 따지지 않는다. */
    private fun isWellFormed(token: String): Boolean {
        val groups = token.trimEnd(',', '，', '.').substringBefore('.').split(',', '，')
        return groups.size == 1 || (groups.first().length in 1..3 && groups.drop(1).all { it.length == 3 })
    }

    private class ProposalRows(
        ocr: OcrResult,
    ) {
        val lines = ocr.lines
        private val geometry by lazy { ItemRowGeometry.boxes(ocr) }

        fun observedRightOf(
            label: OcrLine,
            within: Double = label.height / 2,
        ): List<OcrLine> {
            val mid = label.y + label.height / 2
            return lines.filter { it.id != label.id && it.x > label.x && abs(it.y + it.height / 2 - mid) < within }
        }

        /** 같은 행보다 낮거나 높게, 라벨 높이 안쪽으로 엇갈린 오른쪽 상자(가까운 순). */
        fun staggeredRightOf(label: OcrLine): List<OcrLine> {
            val mid = label.y + label.height / 2
            val sameRow = observedRightOf(label).toSet()
            return (observedRightOf(label, within = label.height) - sameRow)
                .sortedWith(compareBy({ abs(it.y + it.height / 2 - mid) }, { it.x }))
        }

        /** 같은 행 왼쪽에 숫자 없는 민감 번호 라벨 상자가 있고, 그 사이에 숫자가 든 상자가 없다(그 라벨의 값이다). */
        fun followsSensitiveLabel(box: OcrLine): Boolean {
            val mid = box.y + box.height / 2
            val row = lines.filter { it.id != box.id && abs(it.y + it.height / 2 - mid) < box.height / 2 }
            val label =
                row
                    .filter { it.x < box.x && it.text.none { c -> c in '0'..'9' } && sensitiveLabel.containsMatchIn(it.text) }
                    .maxByOrNull { it.x } ?: return false
            return row.none { it.x > label.x && it.x < box.x && it.text.any { c -> c in '0'..'9' } }
        }

        // 관측 좌표에서 값을 얻지 못했을 때만 부른다. 합의가 있는 보정으로도 후보가 여럿이면 값을 고르지 않는다.
        fun <T : Any> correctedValue(
            labels: List<OcrLine>,
            value: (OcrLine) -> T?,
        ): T? {
            if (labels.isEmpty()) return null
            val (boxes, correction) = geometry
            if (correction == null) return null
            return labels.firstNotNullOfOrNull { line ->
                val label = boxes.first { it.line.id == line.id }
                boxes
                    .mapNotNull { other ->
                        if (other.line.x > line.x && other.distance(label) < 0.5 && !other.disagreesWithDirectionOf(label)) {
                            value(other.line)
                        } else {
                            null
                        }
                    }.singleOrNull()
            }
        }
    }

    /** 원·円은 숫자 뒤 금액 접미사, ₩·¥는 숫자 앞, 통화 코드는 앞이 영숫자가 아니거나(뒤에 금액 가능) 독립된 금액 토큰 바로 뒤의 토큰, W는 숫자 바로 앞(₩ 오독)만 센다. 회원번호의 '원', 상품 코드 A1KRW2·A1KRW는 아니다. 공백과 숫자는 두 앱에서 같게 직접 정한다. */
    private const val DIGIT = "[0-9０-９]"

    private val krwMark =
        Regex(
            "(?<=$DIGIT)$WS*원|₩$WS*$DIGIT|(?<![A-Za-z0-9])KRW(?![A-Za-z])|(?<![A-Za-z0-9.,])$DIGIT[0-9０-９,.]*$WS*KRW(?![A-Za-z0-9])|" +
                "(?<![A-Za-z])W(?=$WS*$DIGIT)",
        )
    private val jpyMark =
        Regex(
            "(?<=$DIGIT)$WS*円|[¥￥]$WS*$DIGIT|(?<![A-Za-z0-9])JPY(?![A-Za-z])|(?<![A-Za-z0-9.,])$DIGIT[0-9０-９,.]*$WS*JPY(?![A-Za-z0-9])",
        )

    /**
     * 합계 통화. 합계를 읽은 글자의 표시(금액에 붙은 円·¥, JPY / 원·₩, KRW, ML Kit이 ₩를 W로 읽는 경우 포함)를 먼저 본다. 둘 다 있거나 없으면
     * 사진 전체에서 표시가 붙은 줄이 더 많은 쪽, 그래도 같으면 한글 줄이 2줄 이상이면 KRW, 아니면 JPY(기존 동작)다.
     */
    fun currency(
        totalText: String,
        allTexts: List<String>,
    ): String {
        val krw = krwMark.containsMatchIn(totalText)
        val jpy = jpyMark.containsMatchIn(totalText)
        if (krw != jpy) return if (krw) "KRW" else "JPY"
        val krwLines = allTexts.count { krwMark.containsMatchIn(it) }
        val jpyLines = allTexts.count { jpyMark.containsMatchIn(it) }
        if (krwLines != jpyLines) return if (krwLines > jpyLines) "KRW" else "JPY"
        val hangulLines = allTexts.count { text -> text.any { it in '\uAC00'..'\uD7A3' } }
        return if (hangulLines >= 2) "KRW" else "JPY"
    }

    fun sha256Hex(bytes: ByteArray): String =
        java.security.MessageDigest
            .getInstance("SHA-256")
            .digest(bytes)
            .joinToString("") { "%02x".format(it) }
}
