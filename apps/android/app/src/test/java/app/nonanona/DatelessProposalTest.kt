package app.nonanona

import app.nonanona.feature.receiptimport.AllowedReceiptFields
import app.nonanona.feature.receiptimport.DraftSource
import app.nonanona.feature.receiptimport.FieldProblem
import app.nonanona.feature.receiptimport.IncomingPhoto
import app.nonanona.feature.receiptimport.ItemState
import app.nonanona.feature.receiptimport.OcrLine
import app.nonanona.feature.receiptimport.OcrResult
import app.nonanona.feature.receiptimport.ProcessingFailure
import app.nonanona.feature.receiptimport.ProposedFields
import app.nonanona.feature.receiptimport.ReceiptDraftStore
import app.nonanona.feature.receiptimport.ReceiptProcessor
import app.nonanona.feature.receiptimport.ReviewDraft
import app.nonanona.feature.receiptimport.ReviewForm
import app.nonanona.feature.receiptimport.Validation
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.awt.Color
import java.awt.image.BufferedImage
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import javax.imageio.ImageIO

/** 합계는 있고 날짜가 없는 사진(결제일 없는 캡처, 날짜가 잘린 영수증)의 제안과 확인(#139). iOS `DatelessProposalTests`와 같은 확인이다. */
class DatelessProposalTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun photo(): IncomingPhoto {
        val image = BufferedImage(600, 800, BufferedImage.TYPE_INT_RGB)
        val g = image.createGraphics()
        g.color = Color.WHITE
        g.fillRect(0, 0, 600, 800)
        g.color = Color(60, 60, 60)
        g.fillRect(60, 400, 300, 16)
        g.dispose()
        val bytes = ByteArrayOutputStream().also { ImageIO.write(image, "png", it) }.toByteArray()
        return IncomingPhoto("png") { ByteArrayInputStream(bytes) }
    }

    private val datelessOcr =
        OcrResult(
            600,
            800,
            listOf(
                OcrLine(0, "가상스테이 해변점", 0.1, 0.05, 0.5, 0.04),
                OcrLine(1, "체크인 12월 3일(수) 15:00", 0.1, 0.15, 0.6, 0.03),
                OcrLine(2, "승인번호 49381234", 0.1, 0.5, 0.5, 0.02),
                OcrLine(3, "총액 47,390원", 0.1, 0.7, 0.5, 0.03),
            ),
        )

    private fun processor(store: ReceiptDraftStore) = ReceiptProcessor(store, store.list().single(), { datelessOcr }, JvmFlattener)

    @Test
    fun blankDateProposalConfirmsOnlyWithTypedDate() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            store.create(DraftSource.Share, listOf(photo()))
            val processor = processor(store)
            processor.run()
            val item = processor.snapshot().items.single()
            assertEquals("날짜 없음 실패가 아니라 검토 화면으로 온다", ItemState.Ready, item.state)
            val proposal = processor.proposal(item.id)
            assertEquals(ProposedFields(null, 47_390, "KRW", "가상스테이 해변점"), proposal.fields)
            assertNull("날짜가 없으면 제안 그대로 확인할 수 없다", proposal.fields.allowed())
            assertEquals("가림 후보는 날짜와 관계없다", listOf(2), proposal.suggestedMaskLineIds)

            val blank = ReviewDraft().resolved(proposal)
            assertEquals("", blank.date)
            assertEquals(
                Validation.Invalid(setOf(FieldProblem.Date)),
                ReviewForm.validate(blank.date, blank.amount, blank.currency, blank.merchant),
            )

            processor.saveReview(item.id, ReviewDraft(date = "2026-11-09"))
            val reopened = processor(store)
            assertNull("날짜가 빈 제안이 디스크에서 그대로 열린다", reopened.proposal(item.id).fields.date)
            val typed = reopened.review(item.id)!!.resolved(reopened.proposal(item.id))
            val fields = (ReviewForm.validate(typed.date, typed.amount, typed.currency, typed.merchant) as Validation.Valid).fields
            assertEquals(AllowedReceiptFields("2026-11-09", 47_390, "KRW", "가상스테이 해변점"), fields)
            val receipt = reopened.confirm(item.id, fields, typed.maskLineIds)
            assertTrue(receipt.maskVerified)
            assertEquals("경계를 지나는 값에는 언제나 날짜가 있다", listOf("2026-11-09"), reopened.outboundReceipts().map { it.receipt.fields.date })
        }

    /** 날짜가 늘 있던 이전 판의 제안 파일(이 판 전의 저장 형식 그대로)이 같은 값으로 열리고, 그 값으로 확인된다. */
    @Test
    fun earlierProposalFileStillOpens() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            store.create(DraftSource.Share, listOf(photo()))
            val processor = processor(store)
            processor.run()
            val item = processor.snapshot().items.single()
            val earlier =
                """
                {"pixelWidth":600,"pixelHeight":800,"lines":[
                {"id":0,"text":"架空商店","x":0.1,"y":0.05,"width":0.5,"height":0.04,"corners":null,"numberBox":null,"confidence":null},
                {"id":1,"text":"承認番号 49381234","x":0.1,"y":0.5,"width":0.5,"height":0.02,"corners":null,"numberBox":null,"confidence":null}],
                "fields":{"date":"2026-11-03","amountMinor":1408,"currency":"JPY","merchant":"架空商店"},
                "suggestedMaskLineIds":[1],"maskCheck":{"doubts":[]},"needsTotalReview":false}
                """.trimIndent()
            assertEquals("2026-11-03", JSONObject(earlier).getJSONObject("fields").getString("date"))
            store.proposalFile(store.list().single().id, item.id).writeText(earlier)
            val reopened = processor(store)
            val proposal = reopened.proposal(item.id)
            assertEquals(ProposedFields("2026-11-03", 1408, "JPY", "架空商店"), proposal.fields)
            val resolved = ReviewDraft().resolved(proposal)
            assertEquals(listOf("2026-11-03", "1408"), listOf(resolved.date, resolved.amount))
            val fields =
                (
                    ReviewForm.validate(
                        resolved.date,
                        resolved.amount,
                        resolved.currency,
                        resolved.merchant,
                    ) as Validation.Valid
                ).fields
            assertEquals(proposal.fields.allowed(), fields)
            assertTrue(reopened.confirm(item.id, fields, resolved.maskLineIds).maskVerified)
        }

    private fun line(
        id: Int,
        text: String,
        x: Double,
        y: Double,
        width: Double,
    ) = OcrLine(id, text, x / 720, y / 1560, width / 720, 23.0 / 1560)

    private fun fixed(vararg lines: OcrLine) = OcrResult(720, 1560, lines.toList())

    /** 상단이 잘린 날짜 없는 캡처의 `승인번호 | 번호`(따로 읽힌 상자): 날짜만 넣고 확인해도 경계를 지나는 값에 번호가 없다(#141). */
    @Test
    fun maskedNumberNeverLeavesAsMerchant() =
        runBlocking {
            val ocr =
                fixed(
                    line(0, "승인번호", 30.0, 50.0, 56.0),
                    line(1, "47382615", 240.0, 50.0, 112.0),
                    line(2, "합계 12,300원", 30.0, 200.0, 154.0),
                )
            val store = ReceiptDraftStore(tmp.newFolder())
            store.create(DraftSource.Share, listOf(photo()))
            val processor = ReceiptProcessor(store, store.list().single(), { ocr }, JvmFlattener)
            processor.run()
            val item = processor.snapshot().items.single()
            assertEquals(ItemState.Ready, item.state)
            val proposal = processor.proposal(item.id)
            assertEquals(listOf(0, 1), proposal.suggestedMaskLineIds.sorted())
            val review = ReviewDraft(date = "20261202").resolved(proposal)
            val fields = (ReviewForm.validate(review.date, review.amount, review.currency, review.merchant) as Validation.Valid).fields
            assertTrue(processor.confirm(item.id, fields, review.maskLineIds).maskVerified)
            assertEquals(
                AllowedReceiptFields("2026-12-02", 12_300, "KRW", null),
                processor
                    .outboundReceipts()
                    .single()
                    .receipt.fields,
            )
        }

    /** 같은 배치의 영숫자 번호(`예약번호 | AB12CD` 등): 두 상자를 가림 후보로 고르고, 날짜만 넣고 확인해도 번호가 가게명으로 나가지 않는다(#141). */
    @Test
    fun maskedCodeNeverLeavesAsMerchant() =
        runBlocking {
            for (label in listOf("예약번호", "승인번호", "承認番号", "회원번호", "AUTH CODE")) {
                val ocr =
                    fixed(
                        line(0, label, 30.0, 30.0, 130.0),
                        line(1, "AB12CD", 240.0, 30.0, 120.0),
                        line(2, "합계 26,510원", 30.0, 200.0, 180.0),
                    )
                val store = ReceiptDraftStore(tmp.newFolder())
                store.create(DraftSource.Share, listOf(photo()))
                val processor = ReceiptProcessor(store, store.list().single(), { ocr }, JvmFlattener)
                processor.run()
                val item = processor.snapshot().items.single()
                assertEquals(label, ItemState.Ready, item.state)
                val proposal = processor.proposal(item.id)
                assertEquals(label, listOf(0, 1), proposal.suggestedMaskLineIds.sorted())
                val review = ReviewDraft(date = "20261202").resolved(proposal)
                val fields = (ReviewForm.validate(review.date, review.amount, review.currency, review.merchant) as Validation.Valid).fields
                assertTrue(label, processor.confirm(item.id, fields, review.maskLineIds).maskVerified)
                assertEquals(
                    label,
                    AllowedReceiptFields("2026-12-02", 26_510, "KRW", null),
                    processor
                        .outboundReceipts()
                        .single()
                        .receipt.fields,
                )
            }
        }

    /**
     * 위가 잘린 날짜 없는 캡처의 예약·확인 코드(`예약번호 | KXJQZB`, `예약 코드 | AB12CD`, 반각 가타카나 `予約ｺｰﾄﾞ： | KXJQZB`): 코드 상자를
     * 가림 후보로 골라 사진에서 가리고, 날짜만 넣고 확인해도 코드가 가게명으로 나가지 않는다(#142).
     */
    @Test
    fun bookingCodeNeverLeavesAsMerchant() =
        runBlocking {
            for ((label, code) in listOf("예약번호" to "KXJQZB", "예약 코드" to "AB12CD", "予約ｺｰﾄﾞ：" to "KXJQZB")) {
                val ocr =
                    fixed(
                        line(0, label, 30.0, 30.0, 130.0),
                        line(1, code, 240.0, 30.0, 120.0),
                        line(2, "합계 26,510원", 30.0, 200.0, 180.0),
                    )
                val store = ReceiptDraftStore(tmp.newFolder())
                store.create(DraftSource.Share, listOf(photo()))
                val processor = ReceiptProcessor(store, store.list().single(), { ocr }, JvmFlattener)
                processor.run()
                val item = processor.snapshot().items.single()
                assertEquals(label, ItemState.Ready, item.state)
                val proposal = processor.proposal(item.id)
                assertTrue(label, 1 in proposal.suggestedMaskLineIds)
                assertNull(label, proposal.fields.merchant)
                val review = ReviewDraft(date = "20261202").resolved(proposal)
                assertTrue(label, 1 in review.maskLineIds)
                val fields = (ReviewForm.validate(review.date, review.amount, review.currency, review.merchant) as Validation.Valid).fields
                assertTrue(label, processor.confirm(item.id, fields, review.maskLineIds).maskVerified)
                assertEquals(
                    label,
                    AllowedReceiptFields("2026-12-02", 26_510, "KRW", null),
                    processor
                        .outboundReceipts()
                        .single()
                        .receipt.fields,
                )
            }
        }

    /** `합계 승인번호 W1234` 한 상자: 승인 코드를 금액으로 제안하지 않아 합계 없음 실패이고 경계를 지나는 것이 없다(#141). */
    @Test
    fun maskedNumberNeverLeavesAsAmount() =
        runBlocking {
            val ocr = fixed(line(0, "가상샵", 30.0, 35.0, 42.0), line(1, "합계 승인번호 W1234", 30.0, 87.0, 182.0))
            val store = ReceiptDraftStore(tmp.newFolder())
            store.create(DraftSource.Share, listOf(photo()))
            val processor = ReceiptProcessor(store, store.list().single(), { ocr }, JvmFlattener)
            processor.run()
            val item = processor.snapshot().items.single()
            assertEquals(ItemState.Failed, item.state)
            assertEquals(ProcessingFailure.MissingTotal, item.failure)
            assertTrue(processor.outboundReceipts().isEmpty())
        }

    /** 저장 형식: 날짜가 있으면 이전과 같은 키, 없으면 `date` 키가 빠진다. */
    @Test
    fun storedFieldsKeepEarlierShape() {
        assertEquals("2026-11-03", ProposedFields("2026-11-03", 1, "JPY", null).toJson().getString("date"))
        val blank = ProposedFields(null, 1, "KRW", "가상").toJson()
        assertFalse(blank.has("date"))
        assertNull(ProposedFields.fromJson(JSONObject(blank.toString())).date)
    }
}
