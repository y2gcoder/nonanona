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
    private val datePattern = Regex("(\\d{4})\\s*[-/.年년]\\s*(\\d{1,2})\\s*[-/.月월]\\s*(\\d{1,2})")

    /** 합계 낱말. 한국어 결제 화면의 "총 결제 금액"·"결제금액"과 영수증의 "합계"를 포함한다(ADR-0013). */
    private const val TOTAL = "合計|お会計|支払額|決済金額|total|합계|결제\\s*금액|총\\s*금액"

    /** 소계 줄은 합계로 보지 않는다. */
    private val subtotal = Regex("小計|소계")

    /** 새 규칙의 공백은 유니코드 White_Space 25자로 직접 정한다. 플랫폼 `\s`는 두 앱에서 범위가 달라 같은 입력의 결과가 갈렸다(ADR-0013). */
    private const val WS = "[\\t\\n\\u000B\\f\\r \\u0085\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000]"

    /**
     * 세금·점수 문구와 그 값(`税額合計 ¥49`, `内消費税等 ¥19`, `合計税抜 ¥7,330`, `合計点数 8点`). 줄에서 지운 나머지로 합계를 찾는다.
     * 문구 뒤에서 지우는 것은 글자가 아닌 것과 숫자 하나뿐이라, 세액이 빈 `内消費税 — 合計 ¥1,100`의 합계는 남는다.
     */
    private val taxOrCount =
        Regex("(?:税額$WS*合計|内$WS*消費税等?(?:$WS*合計)?|合計$WS*税抜|合計$WS*点数)[^0-9)）\\p{L}]*(?:[0-9][0-9,，.]*$WS*(?:円|点)?)?")

    /** 결제 캡처의 합계 낱말(`총액`·`총요금`). [TOTAL]로 합계를 찾지 못했을 때만 쓴다. */
    private const val CAPTURE_TOTAL = "총액|총$WS*요금"

    /** 할인·쿠폰·포인트 맥락. 같은 행에 이 낱말이 있으면 [CAPTURE_TOTAL] 후보가 아니다(`쿠폰 할인 총액 5,000원`). */
    private val discount = Regex("할인|쿠폰|포인트|적립|割引|値引|クーポン|ポイント")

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
                // 가게명은 가림이 고른 줄과 민감 라벨 줄을 건너뛴 첫 줄이다(`항공사 예약번호 Q7K2M9`가 가게명이 되지 않게). 없으면 비운다.
                ocr.lines
                    .firstOrNull { it.id !in selection.lineIds && !isSensitiveLabel(it.text) }
                    ?.text
                    ?.trim(),
            ),
            selection.lineIds,
            MaskCheck(doubts, skew, ocr.quality, spread, sensitive),
            needsTotalReview = total.needsReview,
        )
    }

    /** 결제일 라벨(결제일·결제일시·결제 일자, 라벨 끝을 확인해 `결제 일정`은 아니다). 숙소 화면의 체크인처럼 앞에 나오는 다른 날짜보다 우선한다. */
    private val paymentDateLabel = Regex("결제\\s*(?:일시|일자|일)(?![가-힣])")

    /**
     * 지출 날짜: 결제일 라벨 줄의 날짜, 없으면 그 줄과 같은 행 오른쪽 상자의 날짜(가까운 순), 결제일 라벨이 없거나 날짜를 못 찾으면
     * 위에서부터 첫 날짜.
     */
    private fun date(rows: ProposalRows): String? {
        val labels = rows.lines.filter { paymentDateLabel.containsMatchIn(it.text) }
        for (line in labels) {
            isoDate(line.text)?.let { return it }
            rows
                .observedRightOf(line)
                .sortedBy { it.x }
                .firstNotNullOfOrNull { isoDate(it.text) }
                ?.let { return it }
        }
        return rows.correctedValue(labels) { isoDate(it.text) } ?: rows.lines.firstNotNullOfOrNull { isoDate(it.text) }
    }

    fun isoDate(text: String): String? {
        // 실제 OCR 잡음(ML Kit에서 관찰): "2026-1 1-07" → 숫자 사이 공백을 붙인다.
        val m = datePattern.find(text.replace(Regex("(?<=\\d)\\s+(?=\\d)"), "")) ?: return null
        val (y, mo, d) = m.destructured
        if (mo.toInt() !in 1..12 || d.toInt() !in 1..31) return null
        return "%04d-%02d-%02d".format(y.toInt(), mo.toInt(), d.toInt())
    }

    /** 합계 금액과 그 금액을 읽은 글자(통화 판정용). */
    private data class Total(
        val amount: Long,
        val text: String,
        val needsReview: Boolean = false,
    )

    private val totalKeyword = Regex(TOTAL, RegexOption.IGNORE_CASE)
    private val captureKeyword = Regex(CAPTURE_TOTAL)

    // 숫자 바로 뒤에 `点`이 붙고 그 뒤에 글자가 이어지지 않는 수(`2点`, `(2点)`)는 점수라 금액이 아니다(`点数`·`点検`의 `点`은 아니다).
    private const val AMOUNT = "(?<![0-9])([0-9][0-9,，.]*)(?![0-9,，.]*点(?!\\p{L}))"
    private val amountToken = Regex(AMOUNT)

    /** 결제 캡처 낱말 뒤의 금액 꼴: 통화 기호·코드나 원·円 단위가 붙거나 숫자만이고, 쉼표는 세 자리마다다(`RSV-12345`, `010.1234.5678`은 아니다). */
    private const val GROUPED = "[0-9]{1,3}(?:[,，][0-9]{3})+|[0-9]+"
    private const val AMOUNT_FORM = "(?:[¥￥₩W\\\\]|JPY|KRW)?$WS*($GROUPED)$WS*(?:円|원|JPY|KRW)?"
    private val captureInline = Regex("(?:$CAPTURE_TOTAL)(?:$WS|[:：])*$AMOUNT_FORM(?:$WS|\\p{P})*$", RegexOption.IGNORE_CASE)

    // 보정으로 추가하는 후보는 금액 한 상자다. 날짜나 다른 라벨에서 숫자만 떼지 않는다.
    private val amountBox = Regex("""^(?:[¥￥₩W\\]|JPY|KRW)?\s*[0-9][0-9,，.]*\s*(?:円|원|JPY|KRW)?$""", RegexOption.IGNORE_CASE)
    private val captureAmountBox = Regex("^$WS*$AMOUNT_FORM$WS*$", RegexOption.IGNORE_CASE)

    /** 가격 표시: 앞의 통화 기호·코드나 뒤의 円·원·통화 코드. 가림도 가격은 보존하므로 이 표시가 붙은 금액은 민감 번호가 아니다. */
    private val pricedBefore = Regex("(?:[¥￥₩$€£]|JPY|KRW)$WS*$", RegexOption.IGNORE_CASE)
    private val pricedAfter = Regex("^$WS*(?:円|원|JPY|KRW)", RegexOption.IGNORE_CASE)

    /** 가림이 인식하는 민감 라벨(승인·AUTH·承認·카드·会員·예약·TEL, 전화번호 형식, 값이 따로 읽힌 약한 라벨). */
    private fun isSensitiveLabel(text: String) = SensitiveText.isLabel(text) || SensitiveText.isWeakStandaloneLabel(text)

    private fun total(rows: ProposalRows): Total? = mainTotal(rows) ?: captureTotal(rows)

    /** main의 합계 낱말([TOTAL]). 세금·점수 문구는 지우고 읽는다. 민감 번호로 보이는 금액 조각은 건너뛴다([ProposalRows.amountAfter]). */
    private fun mainTotal(rows: ProposalRows): Total? {
        val labels = rows.lines.filter { totalKeyword.containsMatchIn(withoutTax(it.text)) && !subtotal.containsMatchIn(it.text) }
        for (line in labels) {
            val text = withoutTax(line.text)
            val keyword = totalKeyword.find(text) ?: continue
            // 통화는 세액 문구를 지우기 전 줄로 판정한다(`合計 1,100 (内消費税 ¥100)`의 ¥).
            rows.amountAfter(line, text, keyword.range.last + 1, labelBox = true)?.let { return Total(it, line.text) }
            rows
                .observedRightOf(line)
                .firstNotNullOfOrNull { other -> rows.amountAfter(other, other.text)?.let { Total(it, other.text) } }
                ?.let { return it }
        }
        return rows.correctedValue(labels) { other ->
            if (!amountBox.matches(other.text.trim()) || isoDate(other.text) != null) return@correctedValue null
            rows.amountAfter(other, other.text)?.let { Total(it, other.text, needsReview = true) }
        }
    }

    /**
     * 결제 캡처의 합계 낱말([CAPTURE_TOTAL]). 고른 값이 금액 꼴이 아니거나, 라벨·값 연결과 같은 보정 행에 민감 라벨이나 할인 맥락이 있거나,
     * 민감 번호로 보이면([ProposalRows.amountAfter]) 합계가 아니다. 그 숫자는 번호나 할인액일 수 있다.
     */
    private fun captureTotal(rows: ProposalRows): Total? {
        fun rowClear(box: OcrLine) = rows.rowOf(box).none { discount.containsMatchIn(it.text) || isSensitiveLabel(it.text) }
        val labels = rows.lines.filter { captureKeyword.containsMatchIn(it.text) && !subtotal.containsMatchIn(it.text) && rowClear(it) }
        for (line in labels) {
            captureInline.find(line.text)?.let { m ->
                rows.amountAt(line, line.text, m.range.first, m.groups[1]!!.range, labelBox = true)?.let { return Total(it, line.text) }
            }
            rows
                .observedRightOf(line)
                .firstNotNullOfOrNull { other ->
                    if (captureAmountBox.matches(other.text) &&
                        rowClear(other)
                    ) {
                        rows.amountAfter(other, other.text)?.let { Total(it, other.text) }
                    } else {
                        null
                    }
                }?.let { return it }
        }
        return rows.correctedValue(labels) { other ->
            if (!captureAmountBox.matches(other.text) || isoDate(other.text) != null || !rowClear(other)) return@correctedValue null
            rows.amountAfter(other, other.text)?.let { Total(it, other.text, needsReview = true) }
        }
    }

    private fun withoutTax(text: String) = text.replace(taxOrCount, " ")

    private class ProposalRows(
        ocr: OcrResult,
    ) {
        val lines = ocr.lines
        private val geometry by lazy { ItemRowGeometry.boxes(ocr) }

        /** 가림이 고른 줄. 제안의 가림 후보와 같은 계산이다. */
        val masked by lazy { MaskSelector.select(ocr).lineIds.toSet() }

        fun observedRightOf(label: OcrLine): List<OcrLine> {
            val mid = label.y + label.height / 2
            return lines.filter { it.id != label.id && it.x > label.x && abs(it.y + it.height / 2 - mid) < label.height / 2 }
        }

        /** 그 상자와 같은 행의 상자(자신 포함). 관측 좌표의 행과, 보정이 있으면 라벨·값 연결과 같은 보정 좌표의 행을 합친다. */
        fun rowOf(box: OcrLine): List<OcrLine> {
            val mid = box.y + box.height / 2
            val observed = lines.filter { abs(it.y + it.height / 2 - mid) < box.height / 2 }
            val (boxes, correction) = geometry
            if (correction == null) return observed
            val self = boxes.first { it.line.id == box.id }
            return (observed + boxes.filter { it.distance(self) < 0.5 }.map { it.line }).distinct()
        }

        /** 그 상자의 글에서 [from] 뒤의 금액 조각 중 민감 번호가 아닌 첫 값. */
        fun amountAfter(
            box: OcrLine,
            text: String,
            from: Int = 0,
            labelBox: Boolean = false,
        ): Long? = amountToken.findAll(text, from).firstNotNullOfOrNull { amountAt(box, text, from, it.groups[1]!!.range, labelBox) }

        /**
         * 금액 조각이 민감 번호가 아니면 그 값. 가격 표시가 붙은 조각은 가림도 보존하므로 쓴다. 그 밖에는 가림이 그 상자를 고르거나(합계 라벨 상자는
         * 라벨 뒤 금액이라 제외), 라벨과 조각 사이에 민감 라벨이 있거나, 같은 행 왼쪽(관측·보정)이나 바로 위 행의 숫자 없는 민감 라벨과 짝지어지면
         * 버린다.
         */
        fun amountAt(
            box: OcrLine,
            text: String,
            from: Int,
            token: IntRange,
            labelBox: Boolean,
        ): Long? {
            val priced =
                pricedBefore.containsMatchIn(text.substring(0, token.first)) || pricedAfter.containsMatchIn(text.substring(token.last + 1))
            val sensitive =
                !priced && (
                    (!labelBox && box.id in masked) || isSensitiveLabel(text.substring(from, token.first)) || pairedWithLabel(box)
                )
            return if (sensitive) null else text.substring(token).filter { it in '0'..'9' }.toLongOrNull()
        }

        private fun hasDigit(line: OcrLine) = line.text.any { it in '0'..'9' }

        private fun isBareLabel(line: OcrLine) = !hasDigit(line) && isSensitiveLabel(line.text)

        /** 같은 행 왼쪽에 숫자 없는 민감 라벨 상자가 있고 그 사이에 숫자 상자가 없거나, 바로 위 행이 숫자 없이 민감 라벨을 가진 행이다. */
        private fun pairedWithLabel(box: OcrLine): Boolean {
            val row = rowOf(box)
            val left = row.filter { it.id != box.id && it.x < box.x && isBareLabel(it) }.maxByOrNull { it.x }
            if (left != null && row.none { it.x > left.x && it.x < box.x && hasDigit(it) }) return true
            val above = lines.filter { it.y + it.height <= box.y + box.height / 2 && box.y - (it.y + it.height) < box.height * 1.5 }
            val bottom = above.maxOfOrNull { it.y + it.height } ?: return false
            val previous = above.filter { abs(it.y + it.height - bottom) < box.height / 2 }
            return previous.none(::hasDigit) && previous.any { isBareLabel(it) && it.x < box.x + box.width }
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

    /**
     * 원·円은 숫자 뒤 금액 접미사, ₩·¥는 숫자 앞, 통화 코드는 앞이 영숫자가 아니거나(뒤에 금액 가능) 독립된 금액 토큰 바로 뒤의 토큰, W는 숫자 바로
     * 앞(₩ 오독)만 센다. 회원번호의 '원', 상품 코드 A1KRW2·A1KRW는 아니다. 공백과 숫자(0-9, 전각 ０-９)는 두 앱에서 같게 직접 정한다.
     */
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
