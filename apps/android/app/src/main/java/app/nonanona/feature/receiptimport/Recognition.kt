package app.nonanona.feature.receiptimport

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.math.abs
import kotlin.math.max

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
    /** 거래번호에 붙은 날짜의 보존 상자(왼, 위, 오, 아래; 0~1). 번호 앞 여백은 계속 덮는다. */
    val dateBox: List<Double>? = null,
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
    val fields: ProposedFields,
    val suggestedMaskLineIds: List<Int>,
    /** 자동 가림이 불확실한지(가림 확인 필요). 예전 제안 파일에는 없어 [MaskDoubt.Outdated]로 읽는다. */
    val maskCheck: MaskCheck = MaskCheck(),
    /** 보정 행에서 찾았거나 독립된 합계가 서로 다르면 원본에서 확인하도록 안내한다. */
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
                            .put("dateBox", it.dateBox?.let(::JSONArray))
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
                                dateBox = it.optJSONArray("dateBox")?.let { c -> (0 until c.length()).map(c::getDouble) },
                            )
                        }
                    },
                ),
                ProposedFields.fromJson(o.getJSONObject("fields")),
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
 * OCR 줄에서 날짜·합계·통화·가게와 가림 후보를 고른다(native-batch-import 실험에서 옮김). 두 앱의 시험이
 * 같은 표(`apps/fixtures/korean/proposal-fields.json`)를 읽는다.
 */
object ProposalBuilder {
    /** 공백은 유니코드 White_Space 25자로 직접 정한다(ADR-0013). */
    private const val WS = "[\\t\\n\\u000B\\f\\r \\u0085\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000]"
    private const val DATE = "([0-9]{4})$WS*[-/.年년]$WS*([0-9]{1,2})$WS*[-/.月월]$WS*([0-9]{1,2})"

    /** 날짜 숫자는 ASCII 0-9만 읽는다. 공백은 [WS]다. 두 앱의 `\\d`·`\\s` 범위가 달라 직접 정한다. */
    private val datePattern = Regex(DATE)

    /**
     * 합계 낱말. 한국어 결제 화면의 "총 결제 금액"·"결제금액"과 영수증의 "합계"를 포함한다(ADR-0013). 일반 집계 낱말([AGGREGATE])은 받은 돈
     * 문구가 꾸밀 수 있다([FieldName]). ML Kit은 `合計` 사이에 공백을 넣어 읽기도 한다.
     */
    private const val JAPANESE_TOTAL = "合$WS*計"
    private const val AGGREGATE = "$JAPANESE_TOTAL|total|합계|총\\s*금액"
    private const val PAYMENT = "お会計|支払額|決済金額|결제\\s*금액"
    private const val TOTAL = "$AGGREGATE|$PAYMENT"

    /** 소계 줄은 합계로 보지 않는다. */
    private val subtotal = Regex("小計|소계")

    // 상자 끝에 엔 표시 금액 하나가 이어질 때 앞의 전각 세액·점수만 지운다.
    private const val WIDE_TAX_VALUE =
        "[^0-9０-９)）\\p{L}]*(?=[0-9０-９,，.]*[０-９])[0-9０-９][0-9０-９,，.]*(?:$WS*(?:円|点))?" +
            "(?=(?:$WS*[¥￥]$WS*[0-9][0-9,，.]*|$WS+[0-9][0-9,，.]*$WS*円)$WS*$)"

    /**
     * 세금·점수 문구와 그 값(`税額合計 ¥49`, `内消費税等 ¥19`, `合計税抜 ¥7,330`, `合計点数 8点`). 줄 전체가 아니라 이 부분만 지운 나머지로
     * 합계를 찾는다. 문구 뒤에서 지우는 것은 글자가 아닌 것과 숫자 하나뿐이라, 세액이 빈 `内消費税 — 合計 ¥1,100`의 합계는 남는다.
     */
    private val taxOrCount =
        Regex(
            "(?:税額$WS*$JAPANESE_TOTAL|内$WS*消費税等?(?:$WS*$JAPANESE_TOTAL)?|$JAPANESE_TOTAL$WS*(?:税抜|点数))" +
                "(?:$WIDE_TAX_VALUE|[^0-9)）\\p{L}]*(?:[0-9][0-9,，.]*$WS*(?:円|点)?)?)",
        )

    fun make(ocr: OcrResult): OcrProposal {
        if (ocr.lines.isEmpty()) throw ProcessingException(ProcessingFailure.Unreadable)
        val rows = ProposalRows(ocr)
        // 민감 라벨 줄과 같은 기울기 행·다음 행의 번호 조각, 라벨 없는 번호 형식(MaskCheck.kt).
        val selection = MaskSelector.select(ocr)
        val masked = selection.lineIds.toSet()
        val total = total(rows, masked) ?: throw ProcessingException(ProcessingFailure.MissingTotal)
        val date = date(rows)
        val skew = selection.skew?.let(MaskSelector::degrees)
        val spread = selection.spread?.let(MaskSelector::degrees)
        val sensitive = PhotoQuality.worst(ocr.lines, selection.lineIds, ocr.lineQuality)
        val doubts =
            MaskCheck.photoDoubts(skew, spread, ocr.quality, sensitive) +
                (if (selection.unpairedLabel) setOf(MaskDoubt.UnpairedLabel) else emptySet()) +
                (if (selection.mixed) setOf(MaskDoubt.MixedLine) else emptySet())
        return OcrProposal(
            ocr,
            ProposedFields(
                date,
                total.amount,
                total.currency ?: currency(total.text, ocr.lines.map { it.text }),
                merchant(rows, masked),
            ),
            selection.lineIds,
            MaskCheck(doubts, skew, ocr.quality, spread, sensitive),
            needsTotalReview = total.needsReview || hasConflictingTotal(rows, masked, total),
        )
    }

    /**
     * 가게명: 민감 줄을 건너뛴 첫 줄. 번호 라벨에 바로 딸린 값·콜론 배정 값이 있는 줄(`承認番号 4938`, `承認番号：¥4,938`), 알려진 번호 라벨만 있는 줄(`예약번호`),
     * 가림 표기만 있는 줄, 카드·전화·예약 코드 모양([numberShapes])이 든 줄, 예약번호 라벨 아래 값([ProposalRows.booked])은 건너뛴다. 라벨 뒤 수에
     * 지점 표기가 이어지는 상호(`カード館 2号店`, `架空 MEMBER 2号店`)와 가게 정보 번호가 붙은 `架空商店 レジ番号 02`는 남는다. 완전한 전화 라벨과 전화번호로
     * 끝나는 줄(`架空商店 TEL 03-1234-5678`, `架空商店電話0312345678`)과 같은 행 가림 상자에 이어진 카드 앞자리 상자(`架空商店 12345678 | ****-****`)는
     * 앞의 상호만 쓴다. 민감 줄을 건너뛴 뒤 첫 줄이 날짜뿐이면 가게명을 비운다. 그렇게 고른 줄이 가림 후보면 번호 구간을 뺀 나머지에 이름이
     * 있을 때만 가게명이다([named], #141). 예약·확인 코드([BookingCodes], #142)의 짝 라벨 상자는 건너뛰고, 코드 상자에 닿으면 가게명을 비운다.
     */
    private fun merchant(
        rows: ProposalRows,
        masked: Set<Int>,
    ): String? {
        var skipped = false
        for (line in rows.lines) {
            val text = line.text.trim()
            val name =
                phoneTail
                    .find(text)
                    ?.groupValues
                    ?.get(1)
                    ?.trim()
            if (name != null && name.any { it.isLetter() } && !sensitiveLine(name)) return name
            val card = rows.maskNext(line, listOf(line) + rows.observedRightOf(line))?.let { splitCard(text, it) }
            if (card != null) {
                val rest = text.substring(0, card.first).trim()
                if (rest.any { it.isLetter() } && !sensitiveLine(rest)) return rest
            }
            if (card != null || sensitiveLine(text) || line.id in rows.booked || line.id in rows.bookingCodes.labels) {
                skipped = true
                continue
            }
            if (line.id in rows.bookingCodes.codes) return null
            if (skipped && hasDate(text) && datePattern.replace(text, "").replace(dateNoise, "").isEmpty()) return null
            if (line.id in masked && !named(text)) return null
            return text
        }
        return null
    }

    /**
     * 가림 후보 줄에서 번호 구간(숫자가 든 라틴 문자·숫자 낱말: `AB12CD`, `47382615`, `1234-****-5678`)을 뺀 나머지가 이름인지. 글자가 없거나 번호
     * 라벨만 남으면(`승인번호`) 이름이 아니다. 가림이 함께 고른 상호(`Sample Member Cafe`, `架空 MEMBER 2号店`)는 이름이다.
     */
    private fun named(text: String): Boolean {
        fun digit(c: Char) = c in '0'..'9' || c in '０'..'９'

        fun latin(c: Char) = c in 'A'..'Z' || c in 'a'..'z' || c in 'Ａ'..'Ｚ' || c in 'ａ'..'ｚ'
        val rest =
            text
                .split(Regex("$WS+"))
                .filter { word -> word.isNotEmpty() && !(word.any(::digit) && word.all { !it.isLetter() || latin(it) }) }
                .joinToString(" ")
        return rest.any { it.isLetter() } && !sensitiveLine(rest)
    }

    private fun sensitiveLine(text: String) =
        fieldBreaks(storeNumber.replace(text, " ")).let { fields ->
            labelledValue(fields) || pricedAssignment(fields, fields, pricedLabel).isNotEmpty() || approvalField(fields)
        } ||
            standaloneLabel.matches(text) ||
            maskOnly.matches(text) ||
            numberShapes(text).isNotEmpty() ||
            bookingCode.containsMatchIn(text)

    private const val PHONE_LABEL = "(?<![A-Za-z])(?i:TEL|TELEPHONE|PHONE)(?![A-Za-z])\\.?|電話(?:番号)?|전화(?:$WS*번호)?|연락처"
    private val phoneTail = Regex("^(.*?\\S)$WS*(?:$PHONE_LABEL)$WS*[:：]?$WS*(?:$PHONE|(?<![0-9])0[0-9]{9,10}(?![0-9]))$WS*$")
    private val standaloneLabel = Regex("^(?:$ASSIGNED|$NUMBER)$WS*[:：.#\\-]*$")
    private val maskOnly = Regex("^[0-9*＊●•× \\-‐–−]*$MASK[0-9*＊●•× \\-‐–−]*$")
    private val bookingCode = Regex("(?<![A-Za-z0-9])[A-Z]{1,4}[\\-‐–−][0-9]{5,}(?![0-9])")
    private val dateNoise = Regex("[0-9:年月日년월일時分曜火水木金土월화수목금토일()（）$WS/.\\-]")

    /** 결제일 라벨(결제일·결제일시·결제 일자, 라벨 끝을 확인해 `결제 일정`은 아니다). 숙소 화면의 체크인처럼 앞에 나오는 다른 날짜보다 우선한다. */
    private val paymentDateLabel = Regex("결제$WS*(?:일시|일자|일)(?![가-힣])")

    /**
     * 지출 날짜: 결제일 라벨 줄의 날짜, 없으면 그 줄과 같은 행 오른쪽 상자의 날짜(가까운 순), 결제일 라벨이 없거나 날짜를 못 찾으면
     * 위에서부터 첫 날짜. 이 모두에서 날짜를 찾지 못했을 때만 라벨 바로 뒤의 두 자리 연도를 읽는다([shortYearDate]).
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
        return rows.correctedValue(labels) { _, other -> isoDate(other.text) }
            ?: rows.lines.firstNotNullOfOrNull { isoDate(it.text) }
            ?: shortYearDate(rows)
    }

    /** 카드 전표의 `ご利用日`과 결제일 라벨. */
    private val slipDateLabel = Regex("ご利用日|${paymentDateLabel.pattern}")

    /**
     * [slipDateLabel] 자리마다 라벨 뒤 글자. 라벨 구간(직전 숫자·구분 기호 `·|/、,;` 또는 줄 시작 뒤부터 라벨까지)에 다른 날을 뜻하는 낱말이
     * 있으면(`다음 정기 결제일`, `원결제일자`, `次回ご利用日`, `12,000원 결제일`) 건너뛴다.
     */
    private fun standaloneLabels(text: String) =
        slipDateLabel
            .findAll(text)
            .filterNot { label ->
                labelSegment.find(text.substring(0, label.range.first))?.let { otherDay.containsMatchIn(it.groupValues[1]) } == true
            }.map { text.substring(it.range.last + 1) }

    private const val SEGMENT_BREAK = "·・|｜/／、,，;；"
    private val labelSegment = Regex("(?:^|[0-9$SEGMENT_BREAK])([^0-9$SEGMENT_BREAK]*)$")

    /** 미래·과거·정기 거래를 뜻하는 낱말(`원`은 `원 결제일`과 금액 단위 둘 다라 막는다). 이 낱말이 꾸미는 결제일은 이 지출의 날짜가 아니다. */
    private val otherDay = Regex("다음|차기|익월|예정|정기|자동|최근|이전|지난|원|次回|前回|予定|定期|翌月")

    /** 라벨과 값 사이: 공백·콜론·여는 괄호·`/`와 영문 병기 `DATE`. 다른 낱말·번호(`-- 伝票番号`, `の変更期限`)가 끼면 라벨의 값이 아니다. */
    private const val LABEL_GAP = "(?:$WS|[:：(（/／])*(?:DATE(?:$WS|[:：.])*)?"
    private val labelOnly = Regex("^$LABEL_GAP$")

    /** 맨 앞의 두 자리 연도 날짜. 일 뒤에 숫자나 `-숫자`(`26/11/1507`, `26/11/15-0713`)가 이어지면 날짜가 아니다. 시각은 [joinDigits]가 띄어 둔다. */
    private val shortYear =
        Regex("^$LABEL_GAP([0-9]{2})$WS*[-/.年년]$WS*([0-9]{1,2})$WS*[-/.月월]$WS*([0-9]{1,2})(?![0-9])(?!$WS*[-‐–−][0-9])")

    /**
     * 두 자리 연도(20YY)는 독립된 `ご利用日`·결제일 라벨 바로 뒤에서만 읽는다. 라벨 줄에 라벨만 있으면 같은 행 오른쪽 상자(가까운 순), 그다음 라벨
     * 상자와 세로로 겹치는 오른쪽 상자(값이 반 줄 낮게 찍힌 카드 전표)를 보되, 따로 읽힌 `DATE` 같은 상자만 건너뛰고 처음 만난 다른 상자에서 멈춘다
     * (`伝票番号` 상자 너머의 번호는 이 라벨의 값이 아니다).
     */
    private fun shortYearDate(rows: ProposalRows): String? {
        for (line in rows.lines) {
            for (rest in standaloneLabels(line.text)) {
                shortYearDate(rest)?.let { return it }
                if (!labelOnly.matches(rest)) continue
                val row = rows.observedRightOf(line).sortedBy { it.x }
                (row + rows.staggeredRightOf(line).filter { it !in row })
                    .firstOrNull { !labelOnly.matches(it.text) }
                    ?.let { shortYearDate(it.text) }
                    ?.let { return it }
            }
        }
        return null
    }

    private fun shortYearDate(text: String): String? =
        shortYear.find(joinDigits(text))?.let { m ->
            val (y, mo, d) = m.destructured
            calendarDate(2000 + y.toInt(), mo.toInt(), d.toInt())
        }

    private fun calendarDate(m: MatchResult): String? {
        val (y, mo, d) = m.destructured
        return calendarDate(y.toInt(), mo.toInt(), d.toInt())
    }

    /** 실제 OCR 잡음(ML Kit에서 관찰): "2026-1 1-07" → 숫자 사이 공백을 붙인다. 시각(`2:55`, `2 :55`, `20時`, `2시55분`) 앞 공백은 날짜와 시각의 경계라 남긴다. */
    private val digitGap = Regex("(?<=[0-9])$WS+(?=[0-9])(?![0-9]{1,2}$WS*[:：時시])")

    private fun joinDigits(text: String) = digitGap.replace(text, "")

    /** 줄의 첫 날짜. 달력에 없는 날(2월 30일)이면 날짜가 없다. */
    fun isoDate(text: String): String? = datePattern.find(joinDigits(text))?.let(::calendarDate)

    /** 줄의 첫 날짜가 날짜 꼴(월 1~12, 일 1~31)인지. 합계·가게명·품목에서 날짜 상자를 건너뛸 때 쓴다. 달력에 없는 날의 오독(`2026.11.31`)도 날짜 상자다. */
    fun hasDate(text: String) =
        datePattern.find(joinDigits(text))?.destructured?.let { (_, mo, d) -> mo.toInt() in 1..12 && d.toInt() in 1..31 } == true

    private fun calendarDate(
        year: Int,
        month: Int,
        day: Int,
    ): String? {
        val leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        val days = intArrayOf(31, if (leap) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)
        if (month !in 1..12 || day !in 1..days[month - 1]) return null
        return "%04d-%02d-%02d".format(year, month, day)
    }

    /**
     * 합계 금액, 통화 보완용 원문(금액을 읽은 상자와 그 앞에서 지운 같은 행 세액 문구), 금액 토큰에 붙은 통화 표시, 금액으로 읽은 글자
     * ([token], 쉼표 뒤 세 자리를 이어 붙였으면 ASCII로 바꾼 이은 글자).
     */
    private data class Total(
        val amount: Long,
        val text: String,
        val currency: String?,
        val token: String,
        val needsReview: Boolean = false,
    )

    private val totalKeyword = Regex(TOTAL, RegexOption.IGNORE_CASE)

    /**
     * 카드 전표·교통카드 영수증의 단독 `金額`. 줄 맨 앞에 있고 뒤에 글자가 붙지 않을 때만 라벨이다(`上記金額`·`返金額`·품목표 머리
     * `品名 数量 金額`·`金額を`은 아니다). 합계 낱말([totalKeyword])로 금액을 찾지 못한 사진에서만 쓴다([total]).
     */
    private val amountLabel = Regex("^$WS*金額(?!\\p{L})")

    /**
     * 결제 화면·메일 캡처의 합계 라벨 `총액`·`총요금`(사이 공백 허용). 상자 앞에 글자·숫자가 없는 독립 라벨이어야 하고(`상품 총액`, `최소 주문 총액`은
     * 아니다), 뒤에 글자가 붙은 `총액은`도 아니다. 합계 낱말([totalKeyword])과 단독 `金額`으로 금액을 찾지 못한 사진에서만 쓴다([captureTotal]).
     * `지금 결제`는 할인 문구(`지금 결제: 10,000원 할인`)와 가를 수 없어 넣지 않는다.
     */
    private val captureLabel = Regex("^[^\\p{L}\\p{N}]*총$WS*(?:액|요금)(?!\\p{L})")

    /**
     * 결제 캡처 라벨의 행(관측·보정)과 바로 위·아래 줄에 있으면 그 라벨을 쓰지 않는 문구. 번호 라벨·가림 기호([NUMBER]), 번호 없이 읽힌 민감 낱말,
     * 할인·쿠폰·포인트·적립·혜택과 조건 문구(`쿠폰 할인 내역` 아래 `총액`, `총액 10,000원` 아래 `이상 결제 시 무료 취소`)다.
     */
    private val captureBlock =
        Regex("$NUMBER|카드|승인|회원|예약|カード|会員|予約|할인|쿠폰|포인트|적립|혜택|마일|조건|이상|이하|미만|초과|무료|취소|환불")

    /** 결제 캡처 라벨 바로 아래 줄이 앞 줄의 조건을 잇는 시작(`이상 결제 시`, `시 무료`, `까지`). */
    private val captureFollow = Regex("^[^\\p{L}\\p{N}]*(?:이상|이하|미만|초과|이내|부터|까지|시(?:$WS|$))")
    private val letter = Regex("\\p{L}")

    /** 결제 캡처 라벨 위로 이어지는 구역을 할인·적립 구역으로 보는 낱말(`쿠폰 할인 내역`, `포인트 사용 내역`). */
    private val captureSection = Regex("할인|쿠폰|포인트|적립|혜택|마일|조건")

    /** 할인 항목 줄의 음수 금액(`-3,000원`, `- ₩2,000`). 날짜·번호·코드의 하이픈은 앞에 글자·숫자가 붙어 아니다. */
    private val negativeAmount = Regex("(?<![\\p{L}\\p{N}])[-−－]$WS*[₩¥￥W]?$WS*[0-9]")

    /** 결제 캡처 값 뒤 같은 행 상자가 시작가·범위 표시로 시작한다(`부터`, `~`). */
    private val captureSuffix = Regex("^[^\\p{L}\\p{N}~〜～]*(?:부터|이상|이하|미만|초과|이내|까지|[~〜～])")

    /**
     * 결제 캡처 합계의 값. 라벨 뒤 나머지나 상자 전체가 금액 하나다(`총액 120,000원 (세금 포함)`은 아니다). 통화 표시는 앞의 `¥`·`￥`·`₩`·`W`(`₩` 오독)·
     * `JPY`·`KRW`나 뒤의 `円`·`원`·`JPY`·`KRW` 하나이고, 표시가 없으면 쉼표 세 자리 묶음이어야 한다. 숫자는 ASCII `0-9`, 공백은 [WS]다.
     */
    private val captureAmount =
        Regex(
            "^$WS*[:：]?$WS*(?:([¥￥])|(₩|W)|(JPY|KRW))?$WS*([0-9]{1,3}(?:[,，][0-9]{3})+|[0-9]+)$WS*(?:(円)|(원)|(JPY|KRW))?$WS*$",
        )
    private val captureLabelOnly = Regex("^$WS*[:：]?$WS*$")

    // 숫자(전각 포함) 바로 뒤에 `点`이 붙고 그 뒤에 글자가 이어지지 않는 수(`2点`, `(２点)`)는 점수다(`点数`·`点検`의 `点`은 아니다).
    private val count = Regex("[0-9０-９][0-9０-９,，.]*点(?!\\p{L})")
    private val amountToken = Regex("([0-9][0-9,，.]*)(?![0-9０-９,，.]*点(?!\\p{L}))")

    /**
     * 번호 라벨과 가림 기호 두 개 이상(가림의 `*`·`●`·`•`·`×`). 그 뒤의 수는 번호일 수 있다. 한자·한글 라벨은 뒤에 같은 글자가 이어지지 않을 때만
     * 라벨이다(`承認番号`의 `承認`, `電話商店`·`전화상회`의 전화 낱말은 아니다). 영문 라벨(`TEL`, `CARD NO`, `AUTH`, `MEMBER NO`, `BOOKING ID`)은 앞뒤에
     * 영문자가 붙지 않은 낱말만 센다(`HOTEL`, `iPhone`은 아니다). 예약 라벨은 `予約コード`·`予約ID`·`예약코드`처럼 완전한 문구만 센다.
     */
    private const val MASK = "[*＊●•×]{2,}"
    private const val NUMBER =
        "(?:承認|番号|號碼|승인|번호|電話|전화|연락처|予約$WS*(?:コード|(?i:ID|NO))|예약$WS*(?:코드|(?i:ID)))(?!\\p{Lo})|" +
            "(?<![A-Za-z])(?i:TEL|(?:TELE)?PHONE|CARD$WS*NO|AUTH(?:$WS*(?:CODE|NO))?|APPR(?:$WS*(?:NO|CODE))?|MEMBER(?:$WS*NO)?|" +
            "(?:BOOKING|RESERVATION)$WS*(?:ID|NO|CODE|NUMBER))(?![A-Za-z])|$MASK"
    private val mask = Regex(MASK)
    private val numberLabel = Regex(NUMBER)

    /**
     * 번호 라벨·가림 기호 바로 뒤의 값(`承認番号 4938`, `●●●● 4938`, `承認番号 AB4938KRW`). 공백 전까지 한 값을 통째로 읽고([readRun]) 가림의
     * 값 구분자(`-‐–−|_`)로 이은 조각까지 한 번호로 본다(`49–38`). 앞에 통화 표시가 붙은 값(`承認番号 ¥1,200`)은 번호가 아니다. 그룹 1은 라벨이다.
     */
    private const val NUMBER_GAP = "[^0-9０-９\\p{L}¥￥₩]*"
    private const val NUMBER_CHARS = "[0-9０-９A-Za-z*＊●•×,，.]"
    private const val NUMBER_RUN = "(?!JPY|KRW|W[0-9])[0-9０-９A-Za-z]$NUMBER_CHARS*+(?:[\\-‐–−|_]$NUMBER_CHARS++)*+"
    private val labelledRun = Regex("($NUMBER)$NUMBER_GAP($NUMBER_RUN)")
    private val leadingRun = Regex("^$NUMBER_GAP($NUMBER_RUN)")
    private val danglingNumber = Regex("($NUMBER)$NUMBER_GAP$")

    /** 값 바로 뒤의 지점 표기(`2号店`, `2호점`). 뒤에 콜론이 오면 지점 필드 라벨이다(`4938 号店：2`). */
    private val branchAfter = Regex("^$WS*(?:号店|號店|号館|호점|호관|지점)(?!$WS*[:：])")

    /** 완전한 번호 라벨에 콜론으로 직접 배정한 값(`承認番号：4,938 JPY`). 그룹 1이 값이다. */
    private const val ASSIGNED = "(?:承認|カード|会員|予約|電話)$WS*番号|(?:승인|카드|회원|예약|전화)$WS*번호"
    private val assignedRun = Regex("(?:$ASSIGNED)$WS*[:：]$WS*($NUMBER_RUN)")
    private val assignedLabel = Regex("(?:$ASSIGNED)$WS*[:：]$WS*$")

    /**
     * 라벨 없이도 원문 모양으로 번호에 속하는 수. 같은 구분자로 이은 4자리 네 묶음 카드 표기, 0으로 시작해 같은 구분자로 이은 세 묶음
     * 전화번호(`03-1234-5678`, `010.1234.5678`), 가림 기호와 이어져 한 카드 번호가 되는 앞자리([cardShape])다. 자릿수나 선행 0 하나만으로는
     * 번호로 보지 않는다. 통화 표시가 붙은 금액(`¥1200 4111 1111 1111 1111`의 1200)은 번호 모양의 첫 묶음이 아니다([numberShapes]).
     */
    private const val CARD_SEP = "[ \\-‐–−]"

    /**
     * 4자리 묶음(그룹 1), 이어진 가림 기호 묶음(그룹 2), 가림 뒤 끝 4자리(그룹 3, 뒤에 금액 표시가 이어지면 아니다). 가림 기호가 넷 이상이고, 가림으로
     * 끝나는 앞자리 표기(`12345678****`, `1234-5678-****-****`)는 보이는 숫자 8자리 이상·19자 안에서, 끝자리까지 있는 표기는 가림과 끝자리만으로
     * 13자가 안 되고 전체가 13~19자일 때만 앞의 숫자가 그 카드의 것이다([cardOwned]). 가림과 끝자리만으로 완결된 카드(`1200 *****-*****-4938`),
     * 짧은 끝자리 표기(`1200 **** 4938`), 짧은 가림(`2024 **`, `2024 ****`)은 앞 숫자를 갖지 않는다.
     */
    private val cardShape =
        Regex(
            "(?<![0-9])([0-9]{4}(?:$CARD_SEP?[0-9]{4})*)$CARD_SEP?($MASK(?:$CARD_SEP?$MASK)*)" +
                "(?:$CARD_SEP([0-9]{4})(?![0-9,，.]|$WS*(?:円|원)))?",
        )

    private fun cardOwned(match: MatchResult): Boolean {
        val (shown, masked, last) = match.destructured
        val digits = shown.count { it.isDigit() }
        val hidden = masked.count { it in "*＊●•×" }
        val length = digits + hidden + last.length
        return when {
            hidden < 4 -> false
            last.isEmpty() -> digits >= 8 && length <= 19
            else -> hidden + last.length < 13 && length in 13..19
        }
    }

    /** 같은 행 바로 오른쪽 가림 상자(`****-****`, `**** 4938`)만 있는 표기. 감사 문구 같은 다른 글자가 섞이면 카드 값이 아니다. */
    private val maskFragment = Regex("^$WS*$MASK(?:$CARD_SEP?$MASK)*(?:$CARD_SEP[0-9]{4})?$WS*$")
    private val cardGroups = Regex("(?<![0-9])[0-9]{4}([ \\-‐–−])[0-9]{4}\\1[0-9]{4}\\1[0-9]{4}(?![0-9])")
    private const val PHONE = "(?<![0-9])0[0-9]{1,3}(?:[\\-‐–−][0-9]{2,4}[\\-‐–−]|\\.[0-9]{2,4}\\.)[0-9]{4}(?![0-9])"
    private val phone = Regex(PHONE)

    /**
     * [text]에서 [cardShape]·[cardGroups]·[phone] 모양 범위. 통화 표시 바로 뒤에서 시작하거나 카드의 것이 아닌 묶음은 금액일 수 있어 다음 묶음부터
     * 다시 찾는다.
     */
    private fun numberShapes(text: String): List<IntRange> = cardRanges(text) + shapes(text, cardGroups) + shapes(text, phone)

    private fun cardRanges(text: String) = shapes(text, cardShape, ::cardOwned)

    private fun shapes(
        text: String,
        shape: Regex,
        owned: (MatchResult) -> Boolean = { true },
    ): List<IntRange> {
        val found = mutableListOf<IntRange>()
        var match = shape.find(text)
        while (match != null) {
            val keep = !priced(text, match.range.first) && owned(match)
            if (keep) found += match.range
            match = shape.find(text, if (keep) match.range.last + 1 else match.range.first + 1)
        }
        return found
    }

    /** [text] 끝의 숫자가 같은 행 바로 오른쪽 가림 상자 [next]와 이어져 한 카드 번호가 되면 [text] 안의 그 범위(`12345678 | ****-****`). */
    private fun splitCard(
        text: String,
        next: String,
    ): IntRange? {
        val head = text.trimEnd()
        return cardRanges("$head ${next.trim()}").firstOrNull { it.first < head.length && it.last >= head.length }?.let {
            it.first until
                head.length
        }
    }

    /**
     * 번호 라벨마다 그 자리에서 읽은 값([leadingRun], 합계와 같은 값 범위: `AB-4938`, `AB|4938`)이 숫자를 품은 것. 숫자 없는 낱말(`MEMBER Cafe`)은
     * 값이 아니고, 그 낱말이 다음 라벨이면(`承認番号 AUTH 4938`, `Sample Member TEL 0312345678受付`) 그 라벨 자리에서 다시 본다. 콜론 없이 값 바로
     * 뒤에 지점 표기가 붙은 수(`MEMBER 2号店`, `架空承認番号 2호점`)는 상호의 일부이고, 콜론으로 배정된 값(`承認番号：4938号店`, `승인번호: 4938 지점: 2`)은
     * 뒤 문구와 상관없이 번호다. 이름이 번호 필드를 뜻하지 않는 낱말 라벨([wordLabel], `MEMBER`)은 콜론 배정, 줄 끝이나 `｜`로 앞뒤가 닫힌
     * 필드(`MEMBER AB-4938`, `MEMBER 12345678 | STATUS: ACTIVE`), 번호 표시 값일 때만 값을 가진다. 필드 처음에 선 라벨의 번호 표시 값은 모양과
     * 상관없이 번호다(`MEMBER #12345678AB ACTIVE`, `MEMBER #221B STATUS: ACTIVE`). 이름 안 라벨의 번호 표시 값은 필드 끝에 서고 주소·층 표기
     * ([addressNumber], `#2F`, `#２F`, `#B1`, `#221B`)가 아닐 때만 번호다(`Sample Member #12345678`은 번호, `Sample Member #221B Market Street`는
     * 상호). 전화 라벨 값도 주소·층 표기면 전화번호가 아니다(`Sample Cafe|Phone: 2F`). 전화번호 길이의 숫자열([phoneDigits])에 OCR 글자가
     * 한두 개 붙은 값은 주소가 아니다(`TEL: O312345678`, `TEL: 0312345678O`). `Sample Member 12345678`과
     * `Sample Member Cafe5-Phone 2nd Street`의 수도 상호 낱말이다.
     */
    private fun labelledValue(text: String) =
        freeLabel.findAll(text).any { label ->
            val rest = text.substring(label.range.last + 1)
            val run = leadingRun.find(rest)?.groups?.get(1) ?: return@any false
            val gap = rest.substring(0, run.range.first)
            val after = rest.substring(run.range.last + 1)
            val assigned = gap.any { it in ":：" }
            val starts = fieldStart.matches(text.substring(0, label.range.first))
            val ends = fieldEnd.matches(after)
            val address = addressNumber.matches(run.value)
            val marked = numberMark.containsMatchIn(gap) && (starts || (ends && !address))
            val owned = !branchAfter.containsMatchIn(after) && (!wordLabel.matches(label.value) || marked || (starts && ends))
            val fits = !(address && phoneWord.matches(label.value) && !phoneDigits.containsMatchIn(run.value))
            digit.containsMatchIn(run.value) && fits && (assigned || owned)
        }

    private val wordLabel = Regex("(?i)MEMBER")
    private val phoneWord = Regex(PHONE_LABEL)
    private val phoneDigits = Regex("[0-9０-９]{9,}")
    private val numberMark = Regex("[#＃№]")

    /** 주소·층 표기: 숫자 앞뒤에 영문 한두 자가 붙은 값(`2F`, `２F`, `B1`, `221B`, `2nd`). */
    private val addressNumber = Regex("[0-9０-９]+[A-Za-z]{1,2}|[A-Za-z]{1,2}[0-9０-９]+")
    private val fieldStart = Regex("(?:.*[|｜])?$WS*")
    private val fieldEnd = Regex("$WS*(?:[|｜].*)?")

    /** 원문 토큰 밖에 선 번호 라벨. 글자·숫자 뒤에 값 구분자로 이어진 자리(`I-Phone`, `Cafe-Phone: 2F`)는 앞 낱말의 일부다([fieldBreaks]). */
    private const val FREE_LABEL = "(?<![\\p{L}\\p{N}][\\-‐–−|_])(?:$NUMBER)"
    private val freeLabel = Regex(FREE_LABEL)

    /**
     * 필드 경계를 `｜`로 정한다. 파이프 뒤에서 다음 필드가 명시적으로 시작하면(콜론 붙은 라벨 `|AUTH: 4938`, `|STATUS: ACTIVE`, 값으로 닫힌 번호
     * 필드 `|MEMBER 12345678｜`) 그 파이프는 값 구분자가 아니라 필드 구분자다. 공백·전각 파이프와 같은 구조로 본다. 값 안의 파이프(`AB|4938`)는
     * 그대로다. 하이픈·밑줄 뒤 라벨은 자기 콜론이 있고, 앞 토큰이 번호 라벨이거나(`承認番号-AUTH: 4938`) 전화 라벨 값이 전화번호 모양일 때만
     * 경계다. 콜론만으로는 경계가 아니다(`Sample I-Phone: 2F`).
     */
    private val pipeField = Regex("\\|(?=$WS*\\p{L}(?:\\p{L}|$WS)*[:：])")
    private val pipeNumberField = Regex("\\|(?=$WS*(?:$NUMBER)$NUMBER_GAP$NUMBER_RUN$WS*(?:$|｜))")
    private val joinedLabel = Regex("(?<=[\\p{L}\\p{N}])[\\-‐–−|_](?=(?:$NUMBER)$WS*[:：])")
    private val labelBefore = Regex("(?:$NUMBER)$WS*$")
    private val phoneField = Regex("^(?:$PHONE_LABEL)$WS*[:：]$WS*(?:$PHONE|(?<![0-9])0[0-9]{9,10}(?![0-9]))")

    private fun fieldBreaks(text: String): String {
        val piped = pipeNumberField.replace(pipeField.replace(text, "｜"), "｜")
        return joinedLabel.replace(piped) { joiner ->
            val at = joiner.range.first
            val split = labelBefore.containsMatchIn(piped.substring(0, at)) || phoneField.containsMatchIn(piped.substring(at + 1))
            if (split) "｜" else joiner.value
        }
    }

    /**
     * 가게명에서 통화 표시 값을 직접 소유하는 라벨. 완전한 번호 라벨은 콜론이 없어도(`承認番号 ¥4,938`), 그 밖의 번호 라벨은 콜론으로 배정할 때만
     * (`承認：¥4,938`, `AUTH CODE: ¥4,938`) 본다. 구분자(`/`, `(`) 뒤 독립 가격과 콜론 없는 낱말 라벨 뒤 가격(`Sample Member ¥1,200`)은 아니다.
     */
    private val pricedLabel = Regex("(?:(?:$ASSIGNED)$WS*[:：]?|$FREE_LABEL$WS*[:：])$WS*$")
    private val pricedOwner = Regex("${pricedLabel.pattern}|$MASK$WS*$")
    private val pricedOwnerOrStart = Regex("${pricedOwner.pattern}|^$WS*$")

    /**
     * 줄 전체가 승인 필드인 것: 짧은 승인 라벨, 통화 표시 값(뒤 통화 단위 포함: `承認 JPY 4,938円`), 승인 상태(괄호, 끝 문장부호, 콜론으로 명시한
     * 상태 필드 포함: `承認 ¥4,938 承認済。`, `承認 ¥4,938 状態: 承認済`, `承認 ¥4,938 | 状態: 承認済`)만 있다. 상태 필드 앞 구분자는 공백·`｜`·`/`
     * 모두 같은 필드 경계다.
     */
    private const val APPROVED = "承認済み?|승인$WS*완료|(?i:APPROVED)"
    private val approvalLead = Regex("^$WS*(?:承認|승인)$WS*[:：]?$WS*$")
    private val approvalTail =
        Regex(
            "$WS*(?:円|원(?!\\p{L})|(?:JPY|KRW)(?![A-Za-z0-9]))?$WS*" +
                "(?:(?:[|｜/／]$WS*)?(?:状態|상태|(?i:STATUS))$WS*[:：]$WS*)?" +
                "(?:$APPROVED|[(（]$WS*(?:$APPROVED)$WS*[)）])?$WS*[。．.|｜/／]?$WS*",
        )

    private fun approvalField(text: String) =
        pricedAssignment(text, text, approvalLead).any { approvalTail.matches(text.substring(it.last + 1)) }

    /**
     * 같은 원문 [raw]에서 [label]에 바로 붙은 통화 표시 값. 합계는 콜론 배정(`承認番号：¥4,938`, `승인번호: KRW4938`)만, 가게명은 콜론 없는
     * 완전한 번호 라벨 뒤 값(`承認番号 ¥4,938`)과 다른 번호 라벨의 콜론 배정([pricedLabel], `承認：¥4,938`)도 본다. 통화 표시는 합계와 같은 접두 판정으로 찾는다.
     */
    private fun pricedAssignment(
        text: String,
        raw: String,
        label: Regex = assignedLabel,
    ): List<IntRange> =
        amountToken
            .findAll(text)
            .mapNotNull { token ->
                val value = token.groups[1]!!.range
                val before = text.substring(0, value.first)
                val mark = jpyBefore.find(before) ?: krwBefore.find(before) ?: return@mapNotNull null
                val found = label.find(before.substring(0, mark.range.first)) ?: return@mapNotNull null
                value.takeIf { text.substring(found.range.first, value.last + 1) in raw }
            }.toList()

    private fun priced(
        text: String,
        start: Int,
    ) = text.substring(0, start).let { jpyBefore.containsMatchIn(it) || krwBefore.containsMatchIn(it) }

    /**
     * 영문자에 바로 붙거나 `영문자-` 뒤의 수, 뒤에 영문자와 다시 숫자·가림 기호가 이어지는 수는 코드 조각이다(`Q7K2M9`, `RSV-12345`, `1234AB****`).
     * 합계 낱말에 붙은 수(`TOTAL1,200`)와 낱말이 이어지는 금액(`1200VAT`)은 아니다.
     */
    private val letterBefore = Regex("[A-Za-z][\\-‐–−]?$")
    private val letterAfter = Regex("^[A-Za-z]+(?:[0-9]|$MASK)")
    private val totalBefore = Regex("(?:$TOTAL)$WS*[:：]?$WS*$", RegexOption.IGNORE_CASE)
    private val assignedValue = Regex("^$WS*($NUMBER_RUN)")
    private val runPiece = Regex("[^\\-‐–−|_]+")
    private val groupedAmount = Regex("[0-9]{1,3}(?:[,，][0-9]{3})+(?:\\.[0-9]+)?")
    private val digit = Regex("[0-9０-９]")

    /** 가게 정보 번호(ADR-0013, 가림의 가게 정보 예외와 같은 낱말). 승인·카드 번호가 아니다. */
    private val storeNumber = Regex("(?:レジ|登録|端末|POS)$WS*番号|(?:사업자$WS*(?:등록$WS*)?|등록$WS*|가맹점$WS*)번호")
    private val storeRun = Regex("(?:${storeNumber.pattern})$NUMBER_GAP($NUMBER_RUN)")

    /**
     * 같은 행 오른쪽 상자의 첫 값과 좌표상 바로 왼쪽 상자의 관계([ProposalRows.beside]). [MASK]는 가림 기호 상자 옆이라 [NUMBER]와 같고 쉼표 수도 번호다.
     * [ASSIGNED]는 [NUMBER]이면서 왼쪽 상자가 완전한 승인번호 라벨과 콜론으로 끝난 것이다(`承認番号： | 4,938 JPY`, [assignedRun]과 같다).
     */
    private enum class Beside { NONE, NUMBER, MASK, ASSIGNED, DOUBT }

    /**
     * 받은 돈·거스름돈(품목 읽기의 결제 줄 낱말과 같다, 그룹 1)과 환산액 문구(그룹 2, 원화가 대상이라고 적혔으면 그룹 3), 이름을 끊는 구분자(그룹 4),
     * 합계 낱말. 받은 돈·환산액 문구 뒤의 금액은 합계가 아닌 별도 필드다([Field]).
     */
    private val fieldBoundary =
        Regex("(お預り|お預かり|預り|お釣|釣銭|おつり)|((원화$WS*)?환산|換算)|([/／|｜])|(?:$TOTAL)", RegexOption.IGNORE_CASE)
    private val aggregate = Regex("(?:$AGGREGATE)", RegexOption.IGNORE_CASE)

    /**
     * 받은 돈·환산액 필드의 수명. 문구를 지나면 [OPEN], 그 필드의 금액을 읽으면 [READ]다. [OPEN] 동안 문구가 꾸미는 합계 낱말([FieldName])은
     * 필드 이름의 일부이고, 그 밖의 합계 낱말은 필드를 끝낸다. 상자 경계는 필드를 끝내지 않는다.
     */
    private enum class Field { NONE, OPEN, READ }

    /**
     * 열린 필드의 이름을 이어 갈 수 있는 문구. 환산 문구는 모든 합계 낱말을(`원화 환산 결제금액`, `원화 환산 合計`, `換算支払額`), 받은 돈 문구는 일반
     * 집계 낱말만(`お預り合計`) 꾸민다. 구분자(`お預り / 合計`) 뒤의 합계 낱말은 새 라벨이다. 원화 환산 이름을 합계 낱말로 이었는데([titled]) 그 뒤
     * 금액에 엔화 표시가 붙었으면 환산액이 아니므로 그 낱말은 새 라벨이었다([LabelScan.find], `원화 환산 결제금액 ¥1,500`). 대상 통화가 적히지 않은
     * 환산(`換算 合計 ¥1,500`, `円換算合計 ¥1,500`)은 통화로 가르지 않는다.
     */
    private class FieldName(
        val conversion: Boolean,
        val toWon: Boolean,
    ) {
        var titled = false

        fun continuedBy(word: String) = conversion || aggregate.matches(word)
    }

    /**
     * 금액 토큰에 바로 붙은 통화 표시. 같은 줄의 환산 금액(`(원화 환산 ₩4,300)`)은 보지 않는다. 뒤의 円은 항상(`500円税込`), 원은 글자가
     * 이어지지 않을 때만(`원화`의 원은 아니다), 뒤의 통화 코드는 토큰이 영숫자 코드 안이 아니고(`2480KRW`, `AB4938KRW`는 아니다) 코드 뒤에 금액이 오지 않을
     * 때만(`4938 JPY 1,200`의 JPY는 1,200의 것이다) 이 토큰의 표시다.
     */
    private val jpyBefore = Regex("(?:[¥￥]|(?<![A-Za-z0-9])JPY)$WS*$")
    private val krwBefore = Regex("(?:₩|(?<![A-Za-z0-9])KRW|(?<![A-Za-z])W)$WS*$")

    /** `₩`를 잘못 읽은 `W`. 번호 라벨을 지난 뒤에는 원 표시로 보지 않는다(`합계 승인번호 W1234`의 W1234는 승인 코드다, #141). */
    private val bareWonBefore = Regex("(?<![A-Za-z])W$WS*$")
    private val jpyAfter = Regex("^$WS*円")
    private val krwAfter = Regex("^$WS*원(?!\\p{L})")
    private val codeAfter = Regex("^$WS*(JPY|KRW)(?![A-Za-z0-9])(?!$WS*[0-9])")
    private val gluedBefore = Regex("[A-Za-z.,]$")
    private val sharedCode = Regex("$WS*(?:JPY|KRW)$WS*")

    /** 통화 표시·쉼표 묶음 없는 다섯 자리 이상 수만 든 상자. */
    private val idNumberBox = Regex("^$WS*[0-9]{5,}$WS*$")
    private val numberFragmentBox = Regex("^$WS*[0-9０-９]{1,4}$WS*$")

    /**
     * 합계 라벨 행의 [other]가 금액이 아닌 번호인지(#141). 같은 행에 값 없는 번호 라벨 상자가 있으면(`합계 | 47382615 | 승인번호`) 번호 모양
     * 상자([idNumberBox])는 그 라벨의 값이고, 카드 길이(13자리 이상) 수만 든 상자는 라벨 없이도 번호다. 두 앱의 가림 모양이 아니라 글자로
     * 정해 두 앱이 같게 판정한다(`합계 | 카드 | 26510`의 26510은 금액이다).
     */
    private fun numberBox(
        other: OcrLine,
        row: List<OcrLine>,
    ): Boolean {
        if (!idNumberBox.matches(other.text)) return false
        return other.text.count { it in '0'..'9' } >= 13 ||
            row.any { it.id != other.id && numberLabel.containsMatchIn(it.text) && it.text.none { c -> c in '0'..'9' } }
    }

    // 보정으로 추가하는 후보는 금액 한 상자다. 날짜나 다른 라벨에서 숫자만 떼지 않는다.
    private val amountBox = Regex("""^(?:[¥￥₩W\\]|JPY|KRW)?\s*[0-9][0-9,，.]*\s*(?:円|원|JPY|KRW)?$""", RegexOption.IGNORE_CASE)

    /** 단독 `金額` 경로의 보정 금액 상자. 앞뒤 공백까지 [WS]로 두 앱이 같게 세고, 쉼표로 끝나는 조각(`¥4,`)은 받지 않는다. */
    private val amountWordBox =
        Regex("^$WS*(?:[¥￥₩W\\\\]|JPY|KRW)?$WS*[0-9](?:[0-9,，.]*[0-9])?$WS*(?:円|원|JPY|KRW)?$WS*$", RegexOption.IGNORE_CASE)

    /** 단독 `金額` 경로에서 금액으로 읽지 않는 날짜 꼴(`2026/11/08`). */
    private val dateShape = Regex("[0-9]{4}$WS*[-/.年년]$WS*[0-9]{1,2}$WS*[-/.月월]$WS*[0-9]{1,2}")
    private val firstChar = Regex("^$WS*+(.)")

    /**
     * 합계 낱말 뒤 금액, 없으면 같은 행 오른쪽 상자의 금액, 없으면 보정 행의 금액 상자. 라벨 줄과 오른쪽 상자 모두 세금·점수 문구를 지우고
     * 읽는다. 라벨마다 점수·번호를 건너뛴 뒤로는 통화 표시가 붙은 금액만 받는다([LabelScan]). 번호인지 가격인지 모호한 값은 모든 합계 라벨과
     * 보정에서 금액을 찾지 못했을 때만 쓴다(첫 라벨의 것). 앞 라벨의 같은 행에서 받은 돈·환산액 필드 이름으로 읽은 상자(`원화 환산 | 합계 ₩4,300`의
     * 오른쪽)는 따로 합계 라벨로 보지 않는다. 이 모두에서 금액을 찾지 못했을 때만 단독 `金額`([amountLabel])을 라벨로 같은 순서를 밟는다.
     * `金額` 경로는 오른쪽 상자를 좌표 순서로 읽고, 번호에 속하는 상자와 글자 구간을 각각 [ProposalRows.amountWordNumberBox]와
     * [LabelScan]에서 건너뛴다. 합계 낱말로 찾은 금액의 쉼표 형식이 어긋났으면 `金額` 금액이 그 근거([sameGroups])를 갖출 때만
     * 그것으로 바꾼다. 번호 상자([numberBox])는 어느 경로에서도 금액으로 읽지 않는다(#141).
     */
    private fun total(
        rows: ProposalRows,
        masked: Set<Int>,
    ): Total? {
        val main =
            total(rows, totalKeyword, masked, strict = false)
                ?: return total(rows, amountLabel, masked, strict = true) ?: captureTotal(rows)
        if (!commaGroups.matches(main.token) || grouped.matches(main.token)) return main
        return total(rows, amountLabel, masked, strict = true)?.takeIf { sameGroups(main, it) } ?: main
    }

    private val reviewTotalLabel = Regex("^$WS*(合計(?:金額)?|합계)")
    private val reviewDiscountSection = Regex("${captureSection.pattern}|割引|値引|クーポン")

    private fun hasConflictingTotal(
        rows: ProposalRows,
        masked: Set<Int>,
        total: Total,
    ): Boolean {
        val currency = total.currency ?: return false
        val label = reviewTotalLabel.find(total.text)?.groupValues?.get(1) ?: return false
        val prefix = Regex("^$WS*$label")

        fun amount(text: String): Total? = prefix.find(text)?.let { captureAmount(text.substring(it.range.last + 1)) }

        fun independent(line: OcrLine): Boolean {
            if (line.id in masked || rows.blocks(line)) return false
            val row = rows.captureRow(line)
            if (row.size != 1) return false
            val above = rows.rowsAbove(row) { up -> up.any { negativeAmount.containsMatchIn(it.text) } }
            return above.none { up -> up.any { reviewDiscountSection.containsMatchIn(it.text) } }
        }

        val selected = amount(total.text)
        if (selected?.currency != currency || selected.amount != total.amount) return false
        val conflicting =
            rows.lines.any { line ->
                val other = amount(line.text)
                other?.currency == currency && other.amount != total.amount && independent(line)
            }
        return conflicting && rows.lines.any { it.text == total.text && independent(it) }
    }

    /**
     * 결제 캡처 합계. 라벨마다 후보를 하나 읽고([captureCandidate]) 후보 금액이 모두 같을 때만 쓴다. 금액이 서로 다르면(할인 전 소계와 결제
     * 금액처럼) 어느 것이 합계인지 근거가 없어 비운다. 같은 금액이면 관측 좌표 후보, 그다음 통화 표시가 붙은 후보다.
     */
    private fun captureTotal(rows: ProposalRows): Total? {
        val found = rows.lines.mapNotNull { captureCandidate(rows, it) }
        if (found.map { it.amount }.distinct().size != 1) return null
        return found.minWith(compareBy({ it.needsReview }, { it.currency == null }))
    }

    /**
     * 한 결제 캡처 라벨의 금액. 라벨 뒤 나머지, 라벨만 있으면 같은 행 바로 오른쪽 상자 하나를 [captureAmount]로 읽고, 관측 좌표에서 못 찾으면 보정
     * 행의 금액 상자를 확인 안내와 함께 쓴다. 다음이면 후보가 아니다. 같은 행(관측·보정) 왼쪽에 라벨 높이 안으로 붙은, 글자가 든 상자가 있다
     * (독립 라벨이 아니다. 두 칼럼 표의 왼쪽 항목처럼 떨어진 상자는 아니다). 같은 행이나
     * 라벨부터 값까지 가로로 겹치는 바로 위·아래 줄에 [captureBlock] 문구, 카드·전화·예약 코드 모양, 예약번호 값 상자가 있다. 바로 아래 줄이
     * [captureFollow]로 시작한다. 라벨 위로 이어지는 구역([ProposalRows.rowsAbove], 음수 금액 할인 항목 줄을 지나 올라간다)에 [captureSection]
     * 낱말이 있다(구역 제목이 왼쪽에 있고 라벨이 오른쪽에 있어도 같다). 값 뒤 같은 행 상자가 [captureSuffix]로 시작한다. 가림 후보는 앱마다
     * 달라 판단에 쓰지 않는다.
     */
    private fun captureCandidate(
        rows: ProposalRows,
        line: OcrLine,
    ): Total? {
        val label = captureLabel.find(line.text) ?: return null
        val row = rows.captureRow(line)
        if (row.any { rows.attachedLeft(line, it) && letter.containsMatchIn(it.text) }) return null
        val rest = line.text.substring(label.range.last + 1)
        val labelOnly = captureLabelOnly.matches(rest)
        val right = if (labelOnly) rows.observedRightOf(line).minByOrNull { it.x } else null
        val end = maxOf(line.x + line.width, right?.let { it.x + it.width } ?: 0.0)
        val above = rows.adjacent(line, row, end, above = true)
        val below = rows.adjacent(line, row, end, above = false)
        val section = rows.rowsAbove(row) { up -> up.any { negativeAmount.containsMatchIn(it.text) } }.flatten()
        val after = row.filter { it.x > line.x && it.id != line.id && it.id != right?.id && it.x + it.width > end }
        if ((row + above + below).any(rows::blocks) ||
            below.any { captureFollow.containsMatchIn(it.text) } ||
            section.any { captureSection.containsMatchIn(it.text) } ||
            after.any { captureSuffix.containsMatchIn(it.text) }
        ) {
            return null
        }
        if (!labelOnly) return captureAmount(rest)
        right
            ?.takeUnless { it.id in rows.booked }
            ?.let(OcrLine::text)
            ?.let(::captureAmount)
            ?.let { return it }
        return rows.correctedValue(listOf(line)) { _, other ->
            if (other.id in rows.booked || hasDate(other.text)) null else captureAmount(other.text)?.copy(needsReview = true)
        }
    }

    private fun captureAmount(text: String): Total? {
        val m = captureAmount.find(text) ?: return null
        val codes = listOfNotNull(m.groups[3]?.value, m.groups[7]?.value)
        val jpy = m.groups[1] != null || m.groups[5] != null || "JPY" in codes
        val krw = m.groups[2] != null || m.groups[6] != null || "KRW" in codes
        val digits = m.groupValues[4]
        if ((jpy && krw) || (!jpy && !krw && !grouped.matches(digits))) return null
        val plain = digits.filter { it in '0'..'9' }
        if (plain.length > 9 || plain.all { it == '0' }) return null
        val currency =
            when {
                jpy -> "JPY"
                krw -> "KRW"
                else -> null
            }
        return Total(plain.toLong(), text, currency, digits)
    }

    /**
     * 쉼표로 나뉜 금액([commaGroups])과 그중 쉼표 뒤 묶음이 모두 세 자리인 것([grouped]). 둘째가 아닌 첫째(`4,8080`, `1,2345`)는 쉼표 자리를
     * 잘못 읽었을 수 있지만 그것만으로 버리지 않는다([sameGroups]).
     */
    private val commaGroups = Regex("^[0-9]{1,3}(?:[,，][0-9]+)+$")
    private val grouped = Regex("^[0-9]{1,3}(?:[,，][0-9]{3})+$")

    /**
     * 쉼표 형식이 어긋난 합계(`合計金額 ¥4,8080`)를 단독 `金額`의 금액(`¥4,000`)으로 바꿀 근거. `金額` 쪽이 바른 천 단위 금액이고,
     * 첫 쉼표 앞 숫자와 쉼표 수, 통화 표시가 같다. 앞자리가 다르면(`合計 ¥1,2345`와 `金額 ¥2,000`) 바꾸지 않는다. 통화 표시가 없는 합계는
     * 통화를 사진 전체에서 추론하므로 바꾸지 않는다.
     */
    private fun sameGroups(
        main: Total,
        word: Total,
    ) = grouped.matches(word.token) &&
        main.currency != null &&
        word.currency == main.currency &&
        main.token.substringBefore(',').substringBefore('，') == word.token.substringBefore(',').substringBefore('，') &&
        main.token.count { it in ",，" } == word.token.count { it in ",，" }

    private fun total(
        rows: ProposalRows,
        keyword: Regex,
        masked: Set<Int>,
        strict: Boolean,
    ): Total? {
        val labels = rows.lines.filter { keyword.containsMatchIn(withoutTax(it.text)) && !subtotal.containsMatchIn(it.text) }
        val guarded = mutableSetOf<Int>()
        val open = mutableSetOf<Int>()
        val fieldNames = mutableSetOf<Int>()
        val halted = mutableSetOf<Int>()
        var fallback: Total? = null

        fun blocksTail(line: OcrLine) = if (strict) rows.amountWordNumberBox(line) else line.id in masked
        for (line in labels) {
            if (line.id in fieldNames) continue
            val scan = LabelScan(strict = strict)
            val right = rows.observedRightOf(line).let { if (strict) it.sortedBy(OcrLine::x) else it }
            val row = listOf(line) + right
            scan
                .find(
                    line.text,
                    keyword,
                    maskNext = rows.maskNext(line, row),
                    following = rows.next(line, row)?.text,
                    tail = rows.tail(line, row, ::blocksTail),
                )?.let { return it }
            for (other in right) {
                if (scan.halted) break
                if (other.id in rows.booked) continue
                if ((strict && rows.amountWordNumberBox(other)) || numberBox(other, row)) {
                    scan.guarded = true
                    scan.codeOpen = false
                    continue
                }
                scan
                    .find(
                        other.text,
                        beside = rows.beside(other, row, strict),
                        maskNext = rows.maskNext(other, row),
                        following = rows.next(other, row)?.text,
                        tail = rows.tail(other, row, ::blocksTail),
                    )?.let { return it }
                if (scan.namedField) fieldNames += other.id
            }
            if (scan.halted) halted += line.id
            if (fallback == null && !scan.assignedFallback) fallback = scan.fallback
            if (scan.guarded) guarded += line.id
            if (scan.codeOpen) open += line.id
        }
        return rows.correctedValue(labels.filter { it.id !in fieldNames && it.id !in halted }) { label, other ->
            val box = if (strict) amountWordBox.matches(other.text) else amountBox.matches(other.text.trim())
            if (!box || hasDate(other.text) || other.id in rows.booked) return@correctedValue null
            if ((strict && rows.amountWordNumberBox(other)) || numberBox(other, listOf(label) + rows.observedRightOf(label))) {
                return@correctedValue null
            }
            val beside = if (strict) rows.beside(other, rows.captureRow(other), strict = true) else Beside.NONE
            LabelScan(label.id in guarded, label.id in open, strict).find(other.text, beside = beside)?.copy(needsReview = true)
        } ?: fallback
    }

    /**
     * 한 합계 라벨의 후보를 왼쪽부터(라벨 줄, 같은 행 오른쪽 상자 순) 읽는다. 점수·번호 라벨·가림 기호를 지나면 그 라벨 안에서는 통화 표시가
     * 붙은 금액만 받는다. 앞에서 지운 같은 행의 세액 문구는 통화 보완용 원문에 함께 넣는다(`합계 | (内消費税 ¥100) | 1,200`은 한 줄과 같다).
     * 번호 라벨에 딸린 번호는 건너뛴다. 번호인지 가격인지 모호한 값은 [fallback]에 둔다. 그 뒤 통화 표시가 붙은 다른 금액이 모호한 값을
     * 밀어내지만, 받은 돈·환산액 필드([Field])의 금액은 밀어내지 않는다.
     * [strict](단독 `金額` 경로)이면 날짜 꼴과 카드번호 꼴은 번호처럼 건너뛰고, 통화 표시 없는 10자리 이상 수(카드·전화 길이)는 받지 않으며, 쉼표 뒤
     * 공백으로 갈라진 금액을 이어 붙이지 못하면(`¥4, 8081`, 다음 상자가 `8080`인 `¥4,`) 이 라벨을 더 읽지 않는다([halted]). 두 경로 모두 쉼표 뒤가
     * 정확히 세 자리면 잇는다([joined]).
     */
    private class LabelScan(
        var guarded: Boolean = false,
        /** 번호 라벨을 지났고 그 번호 토큰을 아직 읽지 않았는지. 이 동안만 `W`를 원 표시로 보지 않는다(`합계 승인번호 W1234`). 번호를 읽고 난 뒤의 `W12,000`은 `₩` 오독(ADR-0013)이다(#141). */
        var codeOpen: Boolean = false,
        private val strict: Boolean = false,
    ) {
        private val taxes = mutableListOf<String>()
        private var field = Field.NONE
        private var name: FieldName? = null

        /** 쉼표 뒤 공백으로 갈라진 금액을 잇지 못해 이 라벨을 더 읽지 않는지([strict]일 때만). */
        var halted = false
            private set

        /** 마지막 [find]에서 합계 낱말을 받은 돈·환산액 필드 이름의 일부로 읽었는지. */
        var namedField = false
            private set
        var fallback: Total? = null
            private set

        /**
         * [fallback]이 번호 라벨에 콜론으로 배정된 값인지(`合計 承認番号：4,938 JPY`, `承認番号： | 4,938 JPY`). 세액 문구 유무와 관계없다. 스캔
         * 안에서는 보류값으로 남아 뒤의 환산액을 밀어내지 않지만, 최종 합계로는 쓰지 않는다([total]).
         */
        var assignedFallback = false
            private set

        fun find(
            raw: String,
            keyword: Regex? = null,
            beside: Beside = Beside.NONE,
            maskNext: String? = null,
            following: String? = null,
            tail: String? = null,
        ): Total? {
            namedField = false
            taxes += taxOrCount.findAll(raw).map { it.value }
            val text = withoutTax(raw)
            var from = keyword?.let { it.find(text)!!.range.last + 1 } ?: 0
            // 좌표상 번호 라벨 옆 상자는 OCR 배열에서 라벨보다 먼저 읽혀도 그 라벨을 지난 것과 같다.
            if (beside != Beside.NONE) {
                guarded = true
                codeOpen = true
            }
            val labelled = withoutStore(text)
            val numbers = mutableListOf<IntRange>()
            val doubtful = mutableListOf<IntRange>()
            labelledRun.findAll(labelled).forEach {
                val run = it.groups[2]!!
                val owned =
                    mask.matches(it.groupValues[1]) || (strict && pricedLabel.containsMatchIn(labelled.substring(0, run.range.first)))
                readRun(run, owned, numbers, doubtful)
            }
            storeRun.findAll(text).forEach { doubtful += it.groups[1]!!.range }
            numbers += numberShapes(text)
            // 통화 표시 뒤 카드번호 꼴(`¥4111-1111-1111-1111`)도 번호다. 기존 경로의 [numberShapes]는 통화 표시 뒤 꼴을 가격으로 둔다.
            if (strict) numbers += (dateShape.findAll(text) + cardGroups.findAll(text.replace('－', '-'))).map { it.range }
            maskNext?.let { splitCard(text, it) }?.let { numbers += it }
            // 콜론 배정은 세금·가게 정보 문구를 지워 생긴 접점이 아니라 원문에서 라벨부터 값까지 이어질 때만 본다
            // (`承認番号： レジ番号 12,000円`, `承認番号：(内消費税 ¥100) 12,000円`의 12,000은 배정이 아니다).
            val assigned =
                assignedRun
                    .findAll(text)
                    .filter { it.value in raw }
                    .map { it.groups[1]!!.range.first }
                    .toMutableSet()
            if (strict) {
                val owner = if (beside == Beside.NONE || beside == Beside.DOUBT) pricedOwner else pricedOwnerOrStart
                numbers += pricedAssignment(text, raw, owner)
            } else {
                for (value in pricedAssignment(text, raw)) {
                    doubtful += value
                    assigned += value.first
                }
            }
            when (beside) {
                Beside.NUMBER, Beside.MASK, Beside.ASSIGNED -> {
                    leadingRun.find(labelled)?.let {
                        readRun(it.groups[1]!!, strict || beside == Beside.MASK, numbers, doubtful)
                        if (beside == Beside.ASSIGNED && assignedValue
                                .find(raw)
                                ?.groups
                                ?.get(1)
                                ?.range == it.groups[1]!!.range
                        ) {
                            assigned += it.groups[1]!!.range.first
                        }
                    }
                }

                Beside.DOUBT -> {
                    leadingRun.find(text)?.let { doubtful += it.groups[1]!!.range }
                }

                Beside.NONE -> {
                    Unit
                }
            }
            var numberEnd: Int? = null
            val read = mutableSetOf<IntRange>()
            for (m in amountToken.findAll(text, from)) {
                val token = m.groups[1]!!
                val gap = text.substring(from, token.range.first)
                if (skips(gap)) {
                    guarded = true
                    codeOpen = true
                }
                enterField(gap)
                val inField = field != Field.NONE
                val titled = field == Field.OPEN && name?.titled == true && name?.toWon == true
                if (inField) field = Field.READ
                val number = numbers.firstOrNull { token.range.first in it }
                if (number != null) {
                    guarded = true
                    codeOpen = false
                    numberEnd = number.last + 1
                    from = token.range.last + 1
                    continue
                }
                // 모호한 값은 첫 금액 하나로만 읽는다. 같은 값의 뒤 조각(`4938-1234`의 1234)은 따로 금액이 아니다.
                val doubt = doubtful.firstOrNull { token.range.first in it }
                if (doubt != null && !read.add(doubt)) {
                    from = token.range.last + 1
                    continue
                }
                val before = text.substring(0, token.range.first)
                val joined = joined(token.value, text.substring(token.range.last + 1), tail)
                val value = joined?.value ?: token.value
                val after = joined?.after ?: text.substring(token.range.last + 1)
                val code =
                    codeAfter
                        .find(after)
                        ?.takeUnless { gluedBefore.containsMatchIn(before) }
                        ?.groupValues
                        ?.get(1)
                val jpyBehind = jpyAfter.containsMatchIn(after) || code == "JPY"
                val krwBehind = krwAfter.containsMatchIn(after) || code == "KRW"
                // 번호와 금액 사이의 통화 코드(`4938 JPY 12,000원`)는 금액 뒤에 표시가 없을 때만 그 금액의 표시다.
                val front = jpyBehind == krwBehind || numberEnd?.let { sharedCode.matches(text.substring(it, token.range.first)) } != true
                val jpy = jpyBehind || (front && jpyBefore.containsMatchIn(before))
                val krw =
                    krwBehind || (front && krwBefore.containsMatchIn(before) && !(codeOpen && bareWonBefore.containsMatchIn(before)))
                if (strict && value.last() in ",，") {
                    val next = (firstChar.find(after) ?: following?.let(firstChar::find))?.groupValues?.get(1)
                    if (next == null || Character.isDigit(next.codePointAt(0))) {
                        halted = true
                        return null
                    }
                }
                if (strict && !jpy && !krw && value.count { it in '0'..'9' } >= 10) {
                    guarded = true
                    codeOpen = false
                    from = token.range.last + 1
                    continue
                }
                if (!jpy && !krw &&
                    (letterAfter.containsMatchIn(after) || (letterBefore.containsMatchIn(before) && !totalBefore.containsMatchIn(before)))
                ) {
                    guarded = true
                    codeOpen = false
                    from = token.range.last + 1
                    continue
                }
                if (!guarded || jpy || krw) {
                    val amount = value.filter { it in '0'..'9' }.toLongOrNull() ?: return null
                    val found =
                        Total(
                            amount,
                            (listOf(raw) + taxes).joinToString(" "),
                            if (jpy == krw) {
                                null
                            } else if (jpy) {
                                "JPY"
                            } else {
                                "KRW"
                            },
                            value,
                        )
                    val owned = inField && !(titled && found.currency == "JPY")
                    if (doubt == null && (fallback == null || !owned)) return found
                    if (doubt == null) {
                        from = token.range.last + 1
                        continue
                    }
                    if (fallback == null) {
                        fallback = found
                        assignedFallback = doubt.first in assigned
                    }
                    guarded = true
                    codeOpen = false
                    numberEnd = doubt.last + 1
                    from = token.range.last + 1
                    continue
                }
                from = token.range.last + 1
                numberEnd = null
                codeOpen = false
            }
            if (skips(text.substring(from))) {
                guarded = true
                codeOpen = true
            }
            enterField(text.substring(from))
            return null
        }

        /** [text]의 받은 돈·환산액 문구, 구분자, 합계 낱말을 차례로 지나며 [field]를 바꾼다. */
        private fun enterField(text: String) {
            for (m in fieldBoundary.findAll(text)) {
                when {
                    m.groups[1] != null || m.groups[2] != null -> {
                        field = Field.OPEN
                        name = FieldName(m.groups[2] != null, m.groups[3] != null)
                    }

                    m.groups[4] != null -> {
                        name = null
                    }

                    field == Field.OPEN && name?.continuedBy(m.value) == true -> {
                        namedField = true
                        if (name?.conversion == true) name?.titled = true
                    }

                    else -> {
                        field = Field.NONE
                    }
                }
            }
        }
    }

    private fun withoutTax(text: String) = text.replace(taxOrCount, " ")

    /** 쉼표 뒤에서 갈라진 금액을 이은 글자(ASCII 숫자)와 그 뒤 글자. */
    private class Joined(
        val value: String,
        val after: String,
    )

    /** 쉼표로 끝나는 바른 천 단위 앞부분(`4,`, `12,345,`). */
    private val groupedHead = Regex("^[0-9]{1,3}(?:[,，][0-9]{3})*[,，]$")

    /**
     * 이어 붙일 세 자리. 숫자는 ASCII와 전각만 센다(두 앱 같은 명시 집합). 같은 상자에서는 뒤에 숫자·쉼표·마침표·점수·하이픈이 이어지지 않고
     * (공백을 사이에 두어도) 통화 단위(円·원·JPY·KRW)가 아닌 글자가 오지 않아야 하고(`¥4, 8081`, `¥1, 234, 567`, `4, 111-1111`, `₩12,000, 300개`,
     * `₩12,000, 300 개`는 아니다),
     * 다음 상자는 세 자리와 円·원만 있어야 한다.
     */
    private val tailDigits = Regex("^$WS*([0-9０-９]{3})(?!$WS*[0-9０-９,，.点\\-‐–−])(?!$WS*(?!円|원|JPY|KRW)\\p{L})")
    private val tailBox = Regex("^$WS*([0-9０-９]{3})$WS*(?:円|원)?$WS*$")
    private val blank = Regex("^$WS*$")

    /**
     * 쉼표 뒤 공백·전각 숫자로 갈라진 금액(`¥4, 808`, `¥4, ８０８`, 상자가 나뉜 `¥4,` | `808`)을 하나로 잇는다. 쉼표로 끝나는 [value]가 바른 천 단위
     * 앞부분이고 쉼표 뒤가 정확히 세 자리일 때만 잇는다. 같은 상자에 이을 것이 없을 때만 이어 붙일 수 있는 바로 오른쪽 상자 [tail]
     * ([ProposalRows.tail])을 본다.
     */
    private fun joined(
        value: String,
        after: String,
        tail: String?,
    ): Joined? {
        if (!groupedHead.matches(value)) return null
        tailDigits.find(after)?.let { return Joined(value + ascii(it.groupValues[1]), after.substring(it.range.last + 1)) }
        if (tail == null || !blank.matches(after)) return null
        val box = tailBox.find(tail) ?: return null
        return Joined(value + ascii(box.groupValues[1]), tail.substring(box.groups[1]!!.range.last + 1))
    }

    private fun ascii(digits: String) = digits.map { if (it in '０'..'９') '0' + (it - '０') else it }.joinToString("")

    /**
     * 번호 라벨 뒤 값 [run]을 가림의 값 구분자로 나눈 조각 단위로 읽는다. 천 단위 금액 조각 앞까지가 번호다(`4938|1,200円`의 4938). 첫 조각이
     * 천 단위 금액이면(`承認番号 12,000円`) 번호인지 가격인지 모호하다. [owned]이면 첫 조각은 쉼표가 있어도 번호다. 조각 일부만
     * 번호로 자르지 않는다.
     */
    private fun readRun(
        run: MatchGroup,
        owned: Boolean,
        numbers: MutableList<IntRange>,
        doubtful: MutableList<IntRange>,
    ) {
        val start = run.range.first
        var end = start
        for (piece in runPiece.findAll(run.value)) {
            if (!(owned && end == start) && groupedAmount.matches(piece.value.trimEnd(',', '，', '.'))) {
                if (end == start) doubtful += (start + piece.range.first)..(start + piece.range.last)
                break
            }
            end = start + piece.range.last + 1
        }
        if (end > start) numbers += start until end
    }

    /** 가게 정보 번호를 같은 길이의 공백으로 바꾼다. 글자 위치는 그대로다. */
    private fun withoutStore(text: String) = storeNumber.replace(text) { " ".repeat(it.value.length) }

    private fun skips(text: String) = count.containsMatchIn(text) || numberLabel.containsMatchIn(text)

    private class ProposalRows(
        ocr: OcrResult,
    ) {
        val lines = ocr.lines
        private val pixelWidth = ocr.pixelWidth.toDouble()
        private val pixelHeight = ocr.pixelHeight.toDouble()
        private val geometry by lazy { ItemRowGeometry.boxes(ocr) }

        /** 예약번호 라벨 아래 값 상자([BookingValues.ids]). 합계와 가게명으로 쓰지 않는다. */
        val booked by lazy { BookingValues.ids(ocr.lines, ocr.pixelWidth, ocr.pixelHeight) }

        /** 예약·확인 코드 상자와 그 짝 라벨 상자([BookingCodes], #142). 가게명으로 쓰지 않는다. */
        val bookingCodes by lazy { BookingCodes.find(ocr.lines, ocr.pixelWidth, ocr.pixelHeight) }

        /** 좌표상 같은 행에서 [value] 바로 오른쪽 상자. */
        fun next(
            value: OcrLine,
            row: List<OcrLine>,
        ) = row.filter { it.id != value.id && it.x > value.x }.minByOrNull { it.x }

        /**
         * 쉼표로 끝나는 [value]에 이어 붙일 수 있는 오른쪽 상자의 원문. [value]와 같은 인쇄 행([samePrintedRow])인 [row]의 상자 중 가장 가까운
         * 것만 보고, 그 상자를 [blocked]가 제외하거나 두 상자 사이에 [value]와 세로로 겹치는 다른 상자가 끼면 없다. 더 오른쪽 상자로
         * 건너가지 않는다.
         */
        fun tail(
            value: OcrLine,
            row: List<OcrLine>,
            blocked: (OcrLine) -> Boolean,
        ): String? {
            val next = next(value, row.filter { it.id == value.id || samePrintedRow(value, it) }) ?: return null
            if (blocked(next)) return null
            val between =
                lines.any {
                    it.id != value.id && it.id != next.id && it.x > value.x && it.x < next.x &&
                        it.y < value.y + value.height && it.y + it.height > value.y
                }
            return next.text.takeUnless { between }
        }

        /** 기울기 보정 좌표([ItemRowGeometry.boxes])에서 두 상자의 세로 범위가 낮은 쪽 높이의 절반 이상 겹친다. */
        private fun samePrintedRow(
            a: OcrLine,
            b: OcrLine,
        ): Boolean {
            val boxes = geometry.first
            val one = boxes.first { it.line.id == a.id }
            val two = boxes.first { it.line.id == b.id }
            val overlap =
                minOf(one.centerY + one.height / 2, two.centerY + two.height / 2) -
                    maxOf(one.centerY - one.height / 2, two.centerY - two.height / 2)
            return overlap >= minOf(one.height, two.height) / 2
        }

        /** 좌표상 같은 행에서 [value] 바로 오른쪽 상자가 가림 표기만 있고([maskFragment]) 겹침이 줄 높이 안, 간격이 줄 높이 두 배 안이면 그 원문. */
        fun maskNext(
            value: OcrLine,
            row: List<OcrLine>,
        ): String? {
            val next = next(value, row) ?: return null
            if (!maskFragment.matches(next.text)) return null
            val gap = (next.x - value.x - value.width) * pixelWidth
            val height = max(value.height, next.height) * pixelHeight
            return next.text.takeIf { gap >= -height && gap <= 2 * height }
        }

        /**
         * 결제 캡처 라벨의 행: 관측 좌표에서 세로 범위가 낮은 쪽 높이의 절반 이상 겹치는 상자(높이가 다른 상자도 같은 행이다)와 보정 행 상자,
         * [label] 포함.
         */
        fun captureRow(label: OcrLine): List<OcrLine> {
            val observed = lines.filter { it.id == label.id || sameRow(it, label) }
            return (observed + correctedRow(label)).distinctBy { it.id }
        }

        /** 번호 라벨 아래의 짧은 끝 조각은 같은 행에 이어진 번호 조각이 있을 때 번호로 본다. */
        fun amountWordNumberBox(value: OcrLine): Boolean {
            if (value.id in bookingCodes.codes) return true
            val idNumber = idNumberBox.matches(value.text)
            if (!idNumber && !tailBox.matches(value.text)) return false
            val row = captureRow(value)
            if (numberBox(value, row)) return true
            val above = adjacent(value, row, value.x + value.width, above = true).maxByOrNull { it.y + it.height } ?: return false
            if (!standaloneLabel.matches(above.text.trim()) || storeNumber.containsMatchIn(above.text)) return false
            val fragment = next(value, row)
            return idNumber || (fragment != null && attachedLeft(fragment, value) && numberFragmentBox.matches(fragment.text))
        }

        /** 세로 범위가 낮은 쪽 높이의 절반 이상 겹친다(높이가 다른 상자도 같은 행이다). */
        private fun sameRow(
            a: OcrLine,
            b: OcrLine,
        ) = minOf(a.y + a.height, b.y + b.height) - maxOf(a.y, b.y) >= minOf(a.height, b.height) / 2

        /**
         * [row] 위로 이어지는 행들, 가까운 것부터. 가로 위치는 보지 않는다. 바로 위 행(가장 가까운 상자와 그 상자와 같은 행, 세로 틈이 두 행 중
         * 큰 높이의 두 배 안)으로 하나씩 올라가며, [through]가 참인 행이면 계속 올라가고 아니면 그 행까지 넣고 멈춘다.
         */
        fun rowsAbove(
            row: List<OcrLine>,
            through: (List<OcrLine>) -> Boolean,
        ): List<List<OcrLine>> {
            val found = mutableListOf<List<OcrLine>>()
            val seen = row.map { it.id }.toMutableSet()
            var current = row
            while (true) {
                val top = current.minOf { it.y }
                val height = current.maxOf { it.height }
                val nearest = lines.filter { it.id !in seen && it.y + it.height / 2 < top }.maxByOrNull { it.y + it.height } ?: break
                if (top - nearest.y - nearest.height > 2 * max(height, nearest.height)) break
                val up = lines.filter { it.id !in seen && sameRow(it, nearest) }
                found += up
                seen += up.map { it.id }
                if (!through(up)) break
                current = up
            }
            return found
        }

        /** 기울기 보정 좌표에서 [label]과 같은 행의 상자(왼쪽·오른쪽). 보정이 없으면 없다. */
        private fun correctedRow(label: OcrLine): List<OcrLine> {
            val (boxes, correction) = geometry
            if (correction == null) return emptyList()
            val box = boxes.first { it.line.id == label.id }
            return boxes.filter { it.distance(box) < 0.5 && !it.disagreesWithDirectionOf(box) }.map { it.line }
        }

        /**
         * [row] 밖에서 [label]의 바로 위([above]) 또는 아래 줄: [label] 왼쪽 끝부터 [end]까지와 가로로 겹치고, 세로 중심이 [label]보다 그쪽에
         * 있으며, 세로 틈이 두 상자 중 큰 높이의 두 배 안이다.
         */
        fun adjacent(
            label: OcrLine,
            row: List<OcrLine>,
            end: Double,
            above: Boolean,
        ): List<OcrLine> {
            val mid = label.y + label.height / 2
            return lines.filter { other ->
                val gap = if (above) label.y - other.y - other.height else other.y - label.y - label.height
                val side = if (above) other.y + other.height / 2 < mid else other.y + other.height / 2 > mid
                row.none { it.id == other.id } && other.x < end && other.x + other.width > label.x && side &&
                    gap <= 2 * max(label.height, other.height)
            }
        }

        /** [box]가 [label] 왼쪽에 픽셀로 라벨 높이 안의 틈을 두고 붙어 있다(앞 낱말). */
        fun attachedLeft(
            label: OcrLine,
            box: OcrLine,
        ) = box.x < label.x && (label.x - box.x - box.width) * pixelWidth <= label.height * pixelHeight

        /** 결제 캡처 라벨을 쓰지 않게 하는 상자: [captureBlock] 문구, 카드·전화·예약 코드 모양, 예약번호 값 상자. */
        fun blocks(box: OcrLine) =
            box.id in booked || captureBlock.containsMatchIn(box.text) || bookingCode.containsMatchIn(box.text) ||
                numberShapes(box.text).isNotEmpty()

        fun observedRightOf(label: OcrLine): List<OcrLine> {
            val mid = label.y + label.height / 2
            return lines.filter { it.id != label.id && it.x > label.x && abs(it.y + it.height / 2 - mid) < label.height / 2 }
        }

        /** 라벨 상자와 세로로 겹치는 오른쪽 상자(같은 행이 아니어도), 세로 중심이 가까운 순. */
        fun staggeredRightOf(label: OcrLine): List<OcrLine> {
            val mid = label.y + label.height / 2
            return lines
                .filter { it.id != label.id && it.x > label.x && it.y < label.y + label.height && it.y + it.height > label.y }
                .sortedBy { abs(it.y + it.height / 2 - mid) }
        }

        /**
         * 좌표상 같은 행에서 [value] 바로 왼쪽 상자가 번호 라벨·가림 기호로 끝나면 [value]의 첫 값은 그 라벨의 값일 수 있다. OCR 배열 순서는
         * 보지 않는다. 줄 높이 두 배 안으로 붙어 있고 그 라벨 바로 아래 행에 숫자가 든 값이 따로 없으면 번호([Beside.NUMBER])다. 멀리
         * 떨어졌거나, 아래 행에 숫자가 든 값(`4938`, `AB12`)이 있거나, 가게 정보 번호 라벨(`レジ番号`)이면 모호하다([Beside.DOUBT]). 번호이고 라벨이
         * 가림 기호면 [Beside.MASK]다. 번호이고 라벨 상자가 원문에서 승인번호 라벨과 콜론으로 끝나면 [Beside.ASSIGNED]다.
         * 값 상자도 원문에서 값 앞이 공백뿐이어야 콜론 배정이다([LabelScan.find]). `/ 12,000円`처럼 구분자가 앞서면 아니다.
         * 숫자 없는 아래 행 문구(`VISA`)는 근거가 아니다.
         */
        fun beside(
            value: OcrLine,
            row: List<OcrLine>,
            strict: Boolean,
        ): Beside {
            val label = row.filter { it.id != value.id && it.x < value.x }.maxByOrNull { it.x } ?: return Beside.NONE
            val text = withoutTax(label.text)
            if (!danglingNumber.containsMatchIn(text)) return Beside.NONE
            val dangling = danglingNumber.find(withoutStore(text)) ?: return Beside.DOUBT
            val gap = (value.x - label.x - label.width) * pixelWidth
            val limit = 2 * max(label.height, value.height) * pixelHeight
            // OCR 상자의 정규화 좌표를 픽셀로 환산할 때 두 줄 높이와 같은 틈의 반올림 오차만 허용한다.
            if (gap - limit > (if (strict) 0.000001 else 0.0)) return Beside.DOUBT
            val mid = label.y + label.height / 2
            val valueBelow =
                lines.any {
                    val below = it.y + it.height / 2 - mid
                    below > label.height / 2 &&
                        below < label.height * 2 &&
                        it.x < label.x + label.width &&
                        it.x + it.width > label.x &&
                        leadingRun
                            .find(withoutTax(it.text))
                            ?.groupValues
                            ?.get(1)
                            ?.let { run -> digit.containsMatchIn(run) } == true
                }
            return when {
                valueBelow -> Beside.DOUBT
                mask.matches(dangling.groupValues[1]) -> Beside.MASK
                assignedLabel.containsMatchIn(label.text) -> Beside.ASSIGNED
                else -> Beside.NUMBER
            }
        }

        // 관측 좌표에서 값을 얻지 못했을 때만 부른다. 합의가 있는 보정으로도 후보가 여럿이면 값을 고르지 않는다.
        fun <T : Any> correctedValue(
            labels: List<OcrLine>,
            value: (label: OcrLine, other: OcrLine) -> T?,
        ): T? {
            if (labels.isEmpty()) return null
            val (boxes, correction) = geometry
            if (correction == null) return null
            return labels.firstNotNullOfOrNull { line ->
                val label = boxes.first { it.line.id == line.id }
                boxes
                    .mapNotNull { other ->
                        if (other.line.x > line.x && other.distance(label) < 0.5 && !other.disagreesWithDirectionOf(label)) {
                            value(line, other.line)
                        } else {
                            null
                        }
                    }.singleOrNull()
            }
        }
    }

    /** 공백은 [WS], 숫자는 ASCII·전각 `0-9`로 두 앱이 같게 센다(`合計 500　円`의 전각 공백, `￥１３,３００`의 전각 숫자). 원·円은 숫자 뒤 금액 접미사, ₩·¥는 숫자 앞, 통화 코드는 앞이 영숫자가 아니거나(뒤에 금액 가능) 독립된 금액 토큰 바로 뒤의 토큰, W는 숫자 바로 앞(₩ 오독)만 센다. 회원번호의 '원', 상품 코드 A1KRW2·A1KRW는 아니다. */
    private val krwMark =
        Regex(
            "(?<=[0-9０-９])$WS*원|₩$WS*[0-9０-９]|(?<![A-Za-z0-9])KRW(?![A-Za-z])|" +
                "(?<![A-Za-z0-9.,])[0-9０-９][0-9０-９,.]*$WS*KRW(?![A-Za-z0-9])|(?<![A-Za-z])W(?=$WS*[0-9０-９])",
        )
    private val jpyMark =
        Regex(
            "(?<=[0-9０-９])$WS*円|[¥￥]$WS*[0-9０-９]|(?<![A-Za-z0-9])JPY(?![A-Za-z])|(?<![A-Za-z0-9.,])[0-9０-９][0-9０-９,.]*$WS*JPY(?![A-Za-z0-9])",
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
