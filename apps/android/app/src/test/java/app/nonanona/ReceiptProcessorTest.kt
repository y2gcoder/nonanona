package app.nonanona

import app.nonanona.feature.receiptimport.AllowedReceiptFields
import app.nonanona.feature.receiptimport.BoundaryViolation
import app.nonanona.feature.receiptimport.DraftSource
import app.nonanona.feature.receiptimport.IncomingPhoto
import app.nonanona.feature.receiptimport.ItemState
import app.nonanona.feature.receiptimport.MaskRegion
import app.nonanona.feature.receiptimport.MaskShape
import app.nonanona.feature.receiptimport.OcrLine
import app.nonanona.feature.receiptimport.OcrResult
import app.nonanona.feature.receiptimport.OutboundManualEntry
import app.nonanona.feature.receiptimport.PngChunks
import app.nonanona.feature.receiptimport.ProcessingFailure
import app.nonanona.feature.receiptimport.ProcessorError
import app.nonanona.feature.receiptimport.ProcessorException
import app.nonanona.feature.receiptimport.ProposalBuilder
import app.nonanona.feature.receiptimport.ReceiptDraftStore
import app.nonanona.feature.receiptimport.ReceiptFlattener
import app.nonanona.feature.receiptimport.ReceiptProcessor
import app.nonanona.feature.receiptimport.ReceiptRecognizer
import app.nonanona.feature.receiptimport.ReceiptStorageException
import app.nonanona.feature.receiptimport.ReviewDraft
import app.nonanona.feature.receiptimport.ReviewForm
import app.nonanona.feature.receiptimport.Validation
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONArray
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.awt.Color
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger
import javax.imageio.ImageIO

/** 가상 영수증 10장(apps/fixtures/receipts)과 정답으로 처리기를 확인한다. ML Kit 대신 정답 줄 위치로 만든 OCR 대역을 쓴다. */
class ReceiptProcessorTest {
    @get:Rule val tmp = TemporaryFolder()

    private val fixtures = File(System.getProperty("user.dir").orEmpty()).resolve("../../fixtures/receipts").canonicalFile
    private val truths = JSONArray(File(fixtures, "ground-truth.json").readText())

    private fun photos() = (0 until truths.length()).map { i -> fixture(i) }

    private fun fixture(i: Int): IncomingPhoto {
        val file = File(fixtures, truths.getJSONObject(i).getString("file"))
        return IncomingPhoto("png") { file.inputStream() }
    }

    /** 정답의 줄 위치로 만든 결정적 OCR. 정한 호출부터는 [release]까지 붙잡아 둔다(처리 중 종료 재현). */
    private inner class TruthRecognizer(
        private val holdFromCall: Int? = null,
    ) : ReceiptRecognizer {
        val calls = AtomicInteger()
        val active = AtomicInteger()
        var peak = 0
        private val released = CountDownLatch(1)

        fun release() = released.countDown()

        override fun recognize(file: File): OcrResult {
            val n = calls.incrementAndGet()
            synchronized(this) { peak = maxOf(peak, active.incrementAndGet()) }
            try {
                Thread.sleep(30)
                if (holdFromCall != null && n >= holdFromCall) {
                    released.await()
                    throw IllegalStateException("interrupted")
                }
                val bytes = file.readBytes()
                val t =
                    (0 until truths.length()).map { truths.getJSONObject(it) }.first {
                        File(fixtures, it.getString("file")).readBytes().contentEquals(bytes)
                    }
                val w = t.getInt("width").toDouble()
                val h = t.getInt("height").toDouble()
                if (t.getBoolean("unreadable")) return OcrResult(w.toInt(), h.toInt(), emptyList())
                val lines = t.getJSONArray("lines")
                return OcrResult(
                    w.toInt(),
                    h.toInt(),
                    (0 until lines.length()).map { i ->
                        val line = lines.getJSONObject(i)
                        val r = line.getJSONArray("rect")
                        OcrLine(
                            i,
                            line.getString("text"),
                            r.getInt(0) / w,
                            r.getInt(1) / h,
                            (r.getInt(2) - r.getInt(0)) / w,
                            (r.getInt(3) - r.getInt(1)) / h,
                        )
                    },
                )
            } finally {
                active.decrementAndGet()
            }
        }
    }

    /** JVM용 굽기(Android Canvas 대신 ImageIO). 원본 메타데이터를 옮기지 않는다. */
    private val flattener = JvmFlattener

    private fun processor(
        store: ReceiptDraftStore,
        recognizer: ReceiptRecognizer,
    ) = ReceiptProcessor(store, store.list().single(), recognizer, flattener)

    @Test
    fun tenPhotosAtMostTwoAtATimeAndBadPhotoIsIsolated() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            store.create(DraftSource.Share, photos())
            val recognizer = TruthRecognizer()
            val processor = processor(store, recognizer)
            processor.run()
            val manifest = processor.snapshot()

            assertEquals(2, processor.peakInFlight)
            assertTrue(recognizer.peak <= 2)
            assertEquals(9, manifest.items.count { it.state == ItemState.Ready })
            val bad = manifest.items.single { it.state == ItemState.Failed }
            assertTrue(truths.getJSONObject(bad.position - 1).getBoolean("unreadable"))
            assertEquals(ProcessingFailure.Unreadable, bad.failure)

            processor.retry(bad.id)
            processor.run()
            val after = processor.snapshot()
            assertEquals(2, after.items.single { it.id == bad.id }.attempts)
            assertEquals(ItemState.Failed, after.items.single { it.id == bad.id }.state)
            assertEquals(manifest.items.filter { it.id != bad.id }, after.items.filter { it.id != bad.id })
        }

    @Test
    fun interruptedProcessingResumesOnlyUnfinishedPhotos() =
        runBlocking {
            val root = tmp.newFolder("root")
            val store = ReceiptDraftStore(root)
            val draft = store.create(DraftSource.Share, photos())
            val first = TruthRecognizer(holdFromCall = 5)
            val processor = processor(store, first)
            val job = async { processor.run() }
            while (true) {
                val m = store.loadProcessing(draft.id)
                if (m != null && m.items.count { it.state == ItemState.Ready } == 4 &&
                    m.items.count { it.state == ItemState.Processing } == 2
                ) {
                    break
                }
                delay(10)
            }
            // 4장을 끝내고 2장을 읽는 중인 디스크 상태를 복사해 다시 연다(프로세스 종료와 같다).
            val copy = tmp.newFolder("copy")
            root.copyRecursively(copy, overwrite = true)
            first.release()
            job.await()

            val reopened = ReceiptDraftStore(copy)
            val second = TruthRecognizer()
            val resumed = processor(reopened, second)
            assertEquals(2, resumed.snapshot().recoveredCount)
            resumed.run()
            val done = resumed.snapshot()
            assertEquals("끝난 4장은 다시 읽지 않는다", 6, second.calls.get())
            assertEquals(9, done.items.count { it.state == ItemState.Ready })
            assertEquals(listOf(ProcessingFailure.Unreadable), done.items.filter { it.state == ItemState.Failed }.map { it.failure })
            assertEquals(listOf(1, 1, 1, 1, 2, 2, 1, 1, 1, 1), done.items.map { it.attempts })
        }

    @Test
    fun confirmFlattensMasksAndBoundaryReleasesOnlyVerifiedReceipts() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            val draft = store.create(DraftSource.Share, listOf(fixture(0), fixture(1)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            assertTrue("확인 전에는 아무것도 없다", processor.outboundReceipts().isEmpty())

            val id =
                processor
                    .snapshot()
                    .items
                    .first()
                    .id
            val proposal = processor.proposal(id)
            val receipt = processor.confirm(id, proposal.fields.allowed()!!, proposal.suggestedMaskLineIds.toSet())
            val outbound = processor.outboundReceipts()
            assertEquals(listOf(receipt), outbound.map { it.receipt })
            assertArrayEquals(store.artifactFile(draft.id, receipt.artifactFileName!!).readBytes(), outbound.single().artifactPng)

            val artifact = store.artifactFile(draft.id, receipt.artifactFileName!!).readBytes()
            val original = store.photoFile(draft.id, draft.photos[0].name).readBytes()
            assertFalse(artifact.contentEquals(original))
            assertTrue(PngChunks.allowed.containsAll(PngChunks.names(artifact)))
            assertFalse(String(artifact, Charsets.ISO_8859_1).contains("SYNTHETIC-ORIGINAL-METADATA"))
            val masked = ImageIO.read(artifact.inputStream())
            val source = ImageIO.read(original.inputStream())
            val sensitive = truths.getJSONObject(0).getJSONArray("sensitive")
            var ink = 0
            for (i in 0 until sensitive.length()) {
                val r = sensitive.getJSONObject(i).getJSONArray("rect")
                for (y in r.getInt(1) until r.getInt(3)) {
                    for (x in r.getInt(0) until r.getInt(2)) {
                        val c = Color(source.getRGB(x, y))
                        if (c.red < 128 && c.green < 128 && c.blue < 128) {
                            ink++
                            assertEquals(0x000000, masked.getRGB(x, y) and 0xFFFFFF)
                        }
                    }
                }
            }
            assertTrue(ink > 0)

            // 가림 사본이 원본으로 바뀌면 내보내지 않는다.
            store.artifactFile(draft.id, receipt.artifactFileName!!).writeBytes(original)
            try {
                processor.outboundReceipts()
                fail("boundary must fail closed")
            } catch (e: BoundaryViolation) {
                assertEquals("artifact_hash_mismatch", e.reason)
            }
            assertArrayEquals(original, store.photoFile(draft.id, draft.photos[0].name).readBytes())
        }

    @Test
    fun confirmRejectsInvalidFieldsAndWrongState() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            store.create(DraftSource.Share, listOf(fixture(0), fixture(9)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            val items = processor.snapshot().items

            fun expect(
                error: ProcessorError,
                block: suspend () -> Unit,
            ) = runBlocking {
                try {
                    block()
                    fail("expected $error")
                } catch (e: ProcessorException) {
                    assertEquals(error, e.error)
                }
            }
            expect(
                ProcessorError.InvalidFields,
            ) { processor.confirm(items[0].id, AllowedReceiptFields("2026-13-40", 100, "JPY", null), emptySet()) }
            expect(
                ProcessorError.WrongState,
            ) { processor.confirm(items[1].id, AllowedReceiptFields("2026-11-03", 100, "JPY", null), emptySet()) }
        }

    /**
     * 제안이 놓친 민감한 줄(전화·카드)을 사용자가 고친다: 전화 줄은 OCR 줄로, 카드 줄은 직접 더한 띠로 가린다.
     * 미리보기와 확인한 사본이 같은 바이트이고, 두 줄 모두 검정이다. 미리보기는 디스크에 쓰지 않는다(iOS와 같은 경우).
     */
    @Test
    fun correctedMissedMasksAreBakedLikeThePreview() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            val draft = store.create(DraftSource.Share, listOf(fixture(0)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            val id =
                processor
                    .snapshot()
                    .items
                    .single()
                    .id
            val tel =
                processor
                    .proposal(id)
                    .ocr.lines
                    .first { it.text.contains("TEL") }
            val region = MaskRegion.of("card", 79, 6)

            val preview = processor.preview(id, setOf(tel.id), listOf(region))
            assertEquals(2, preview.maskCount)
            assertEquals(
                ItemState.Ready,
                store
                    .loadProcessing(draft.id)!!
                    .items
                    .single()
                    .state,
            )
            assertFalse("미리보기는 디스크에 쓰지 않는다", store.artifactFile(draft.id, "$id.png").exists())

            val proposal = processor.proposal(id)
            val receipt = processor.confirm(id, proposal.fields.allowed()!!, setOf(tel.id), listOf(region))
            val artifact = store.artifactFile(draft.id, receipt.artifactFileName!!).readBytes()
            assertArrayEquals("보여 준 미리보기와 같은 사본", preview.pngBytes, artifact)
            val image = ImageIO.read(artifact.inputStream())

            fun black(y: Int) = (0 until image.width step image.width / 10).all { image.getRGB(it, y) and 0xFFFFFF == 0 }
            for (y in 166 until 188) assertTrue("TEL $y", black(y))
            for (y in 597 until 621) assertTrue("card $y", black(y))
            assertFalse("다른 줄은 그대로", black(400))
        }

    /** 읽지 못한 사진: 다시 읽어도 실패 → 직접 입력 값이 다시 읽기를 지나도 남고 → 사본 없이 확인 → 경계는 내보내지 않는다. */
    @Test
    fun manualEntrySurvivesRetryAndNeverLeavesDevice() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            val draft = store.create(DraftSource.Share, listOf(fixture(0), fixture(9)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            val failed =
                processor
                    .snapshot()
                    .items
                    .single { it.state == ItemState.Failed }
                    .id
            processor.saveReview(failed, ReviewDraft(date = "2026-11-08", amount = "1760", merchant = "ゆきみ茶屋"))
            processor.retry(failed)
            assertEquals("다시 읽는 중에도 직접 입력이 남는다", "1760", processor.review(failed)?.amount)
            processor.run()
            assertEquals(
                2,
                processor
                    .snapshot()
                    .items
                    .single { it.id == failed }
                    .attempts,
            )
            val resolved = processor.review(failed)!!.resolved(null)
            assertEquals("JPY", resolved.currency)
            val fields =
                (
                    ReviewForm.validate(
                        resolved.date,
                        resolved.amount,
                        resolved.currency,
                        resolved.merchant,
                    ) as Validation.Valid
                ).fields
            val manual = processor.confirmManual(failed, fields)
            assertTrue(manual.isManualEntry)
            assertEquals(
                ItemState.Confirmed,
                store
                    .loadProcessing(draft.id)!!
                    .items
                    .single { it.id == failed }
                    .state,
            )
            assertFalse("확인하면 검토 입력을 지운다", store.reviewFile(draft.id, failed).exists())
            assertTrue("직접 입력(사본 없음)은 사본 경계로 내보내지 않는다", processor.outboundReceipts().isEmpty())
            assertEquals("직접 입력은 허용 필드만 따로 내보낸다", listOf(OutboundManualEntry(failed, fields)), processor.outboundManualEntries())

            val ready =
                processor
                    .snapshot()
                    .items
                    .single { it.state == ItemState.Ready }
                    .id
            val proposal = processor.proposal(ready)
            processor.confirm(ready, proposal.fields.allowed()!!, proposal.suggestedMaskLineIds.toSet())
            assertEquals(listOf(ready), processor.outboundReceipts().map { it.receipt.itemId })
        }

    @Test
    fun reviewDraftIsDurableAndOverridesOnlyWhatUserChanged() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            store.create(DraftSource.Share, listOf(fixture(0)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            val id =
                processor
                    .snapshot()
                    .items
                    .single()
                    .id
            processor.saveReview(id, ReviewDraft(amount = "1500", regions = listOf(MaskRegion.of("r", 10))))
            // 처리기를 새로 만든다(앱 종료 뒤 다시 열기와 같다).
            val reopened = processor(store, TruthRecognizer())
            val proposal = reopened.proposal(id)
            val resolved = reopened.review(id)!!.resolved(proposal)
            assertEquals("1500", resolved.amount)
            assertEquals("고치지 않은 값은 제안 그대로", "2026-11-03", resolved.date)
            assertEquals(listOf(10), resolved.regions.map { it.topPercent })
            assertEquals(proposal.suggestedMaskLineIds.toSet(), resolved.maskLineIds)
            val fields =
                (
                    ReviewForm.validate(
                        resolved.date,
                        resolved.amount,
                        resolved.currency,
                        resolved.merchant,
                    ) as Validation.Valid
                ).fields
            reopened.confirm(id, fields, resolved.maskLineIds, resolved.regions)
            try {
                reopened.saveReview(id, ReviewDraft())
                fail("확인한 사진은 고칠 수 없다")
            } catch (e: ProcessorException) {
                assertEquals(ProcessorError.WrongState, e.error)
            }
        }

    /** 경로 조각(processing.json, reviews/)으로 쓰기 실패를 켜고 끈다. */
    private class WriteFaults {
        @Volatile var failing: Set<String> = emptySet()

        fun shouldFail(file: File) = failing.any { file.path.contains(it) }
    }

    private fun expectStorageFailure(block: suspend () -> Unit) =
        runBlocking {
            try {
                block()
                fail("expected storage failure")
            } catch (e: ReceiptStorageException) {
                // 기대한 실패
            }
        }

    /**
     * 확인 상태를 디스크에 쓰지 못하면 확인되지 않은 것으로 남는다: 알림도 없고, 검토 입력은 그대로(사본은 지움),
     * 처리기를 다시 만들어도(앱 재시작) 확인 전이다. 쓰기가 돌아오면 같은 입력으로 확인된다(iOS와 같은 경우).
     */
    @Test
    fun confirmThatCannotBeWrittenLeavesReceiptUnconfirmedAcrossRestart() =
        runBlocking {
            val faults = WriteFaults()
            val store = ReceiptDraftStore(tmp.newFolder(), writeFault = faults::shouldFail)
            val draft = store.create(DraftSource.Share, listOf(fixture(0), fixture(9)))
            var changes = 0
            val processor = ReceiptProcessor(store, draft, TruthRecognizer(), flattener, onChange = { changes++ })
            processor.run()
            val ready =
                processor
                    .snapshot()
                    .items
                    .single { it.state == ItemState.Ready }
                    .id
            val failed =
                processor
                    .snapshot()
                    .items
                    .single { it.state == ItemState.Failed }
                    .id
            val proposal = processor.proposal(ready)
            processor.saveReview(ready, ReviewDraft(amount = "1500"))
            processor.saveReview(failed, ReviewDraft(date = "2026-11-08", amount = "1760"))

            faults.failing = setOf("processing.json")
            val fields = AllowedReceiptFields("2026-11-03", 1500, "JPY", "さくら食堂")
            val manual = AllowedReceiptFields("2026-11-08", 1760, "JPY", null)
            val before = changes
            expectStorageFailure { processor.confirm(ready, fields, proposal.suggestedMaskLineIds.toSet()) }
            expectStorageFailure { processor.confirmManual(failed, manual) }
            assertEquals("확인 상태를 알리지 않는다", before, changes)
            assertEquals(listOf(ItemState.Ready, ItemState.Failed), processor.snapshot().items.map { it.state })
            assertEquals("1500", processor.review(ready)?.amount)
            assertEquals("1760", processor.review(failed)?.amount)
            assertFalse("사본을 남기지 않는다", store.artifactFile(draft.id, "$ready.png").exists())
            assertTrue(processor.outboundReceipts().isEmpty())

            faults.failing = emptySet()
            val reopened = ReceiptProcessor(store, draft, TruthRecognizer(), flattener)
            assertEquals(listOf(ItemState.Ready, ItemState.Failed), reopened.snapshot().items.map { it.state })
            assertEquals("1500", reopened.review(ready)?.amount)
            reopened.confirm(ready, fields, proposal.suggestedMaskLineIds.toSet())
            reopened.confirmManual(failed, manual)
            assertEquals(listOf(ItemState.Confirmed, ItemState.Confirmed), reopened.snapshot().items.map { it.state })
            assertFalse("확인이 남은 뒤에 지운다", store.reviewFile(draft.id, ready).exists())
        }

    /** 검토 입력을 쓰지 못하면 던지고, 디스크에는 마지막으로 쓴 입력이 남는다. 늦게 도착한 오래된 입력은 쓰지 않는다. */
    @Test
    fun draftSaveFailureKeepsLastDurableDraftAndOrderIsByRevision() =
        runBlocking {
            val faults = WriteFaults()
            val store = ReceiptDraftStore(tmp.newFolder(), writeFault = faults::shouldFail)
            val draft = store.create(DraftSource.Share, listOf(fixture(0)))
            val processor = ReceiptProcessor(store, draft, TruthRecognizer(), flattener)
            processor.run()
            val id =
                processor
                    .snapshot()
                    .items
                    .single()
                    .id
            processor.saveReview(id, ReviewDraft(amount = "100"), revision = 1)
            faults.failing = setOf("reviews/")
            expectStorageFailure { processor.saveReview(id, ReviewDraft(amount = "200"), revision = 2) }
            assertEquals("100", processor.review(id)?.amount)
            faults.failing = emptySet()
            processor.saveReview(id, ReviewDraft(amount = "300"), revision = 4)
            processor.saveReview(id, ReviewDraft(amount = "250"), revision = 3)
            assertEquals("오래된 입력이 새 입력을 덮지 않는다", "300", processor.review(id)?.amount)
        }

    // 초안마다 처리기 하나(DraftProcessors). 시작 읽기와 공유로 받은 초안 읽기가 겹치는 순서를 게이트로 정해 재현한다.

    /** 처리기 만들기를 게이트로 붙잡을 수 있는 공장. 몇 번 만들었는지 센다. */
    private inner class GatedFactory(
        private val store: ReceiptDraftStore,
        private val recognizer: ReceiptRecognizer,
    ) {
        val creations = AtomicInteger()
        var entered = CompletableDeferred<Unit>()
        var gate: CompletableDeferred<Unit>? = null
        var failNext = false

        suspend fun create(draft: app.nonanona.feature.receiptimport.ReceiptDraft): ReceiptProcessor {
            creations.incrementAndGet()
            entered.complete(Unit)
            gate?.await()
            if (failNext) {
                failNext = false
                throw java.io.IOException("synthetic create failure")
            }
            return ReceiptProcessor(store, draft, recognizer, flattener)
        }
    }

    /**
     * 시작과 공유 가져오기가 같은 초안의 처리기를 동시에 요청한다: 첫 요청이 만들기 중간(디스크 읽기)에 멈춘 사이 둘째 요청이
     * 와도 처리기는 하나이고, 둘 다 같은 처리기를 받는다. 두 쪽이 모두 run()을 불러도 사진마다 OCR은 한 번이다.
     */
    @Test
    fun overlappingAcquisitionsShareOneProcessorAndOneOcrPass() =
        runBlocking(Dispatchers.Default) {
            val store = ReceiptDraftStore(tmp.newFolder())
            val draft = store.create(DraftSource.Share, listOf(fixture(0), fixture(9)))
            val recognizer = TruthRecognizer()
            val factory = GatedFactory(store, recognizer).apply { gate = CompletableDeferred() }
            val registry = DraftProcessors({ store.list() }, factory::create)

            val startup = async { registry.acquire(draft).also { it.run() } }
            factory.entered.await()
            val import = async { registry.acquire(draft).also { it.run() } }
            repeat(20) { yield() } // 둘째 요청이 잠금 앞에서 기다리게 한다
            assertEquals("만들기 중에는 아직 넣지 않는다", null, registry[draft.id])
            factory.gate!!.complete(Unit)
            val a = startup.await()
            val b = import.await()
            assertTrue("같은 처리기", a === b)
            assertEquals("처리기는 하나만 만든다", 1, factory.creations.get())
            a.run()
            assertEquals("사진마다 OCR 한 번", 2, recognizer.calls.get())
            assertEquals(listOf(1, 1), a.snapshot().items.map { it.attempts })
        }

    /** 만들다 취소되거나 실패해도 다음 요청은 새로 만든다(실패가 남지 않는다). */
    @Test
    fun cancelledOrFailedCreationDoesNotPoisonTheNextAcquisition() =
        runBlocking(Dispatchers.Default) {
            val store = ReceiptDraftStore(tmp.newFolder())
            val draft = store.create(DraftSource.Share, listOf(fixture(0)))
            val factory = GatedFactory(store, TruthRecognizer()).apply { gate = CompletableDeferred() }
            val registry = DraftProcessors({ store.list() }, factory::create)

            val cancelled = launch { registry.acquire(draft) }
            factory.entered.await()
            cancelled.cancel()
            cancelled.join()
            assertEquals(null, registry[draft.id])

            factory.gate = null
            factory.failNext = true
            try {
                registry.acquire(draft)
                fail("expected synthetic failure")
            } catch (e: java.io.IOException) {
                assertEquals(null, registry[draft.id])
            }
            val processor = registry.acquire(draft)
            assertTrue(registry[draft.id] === processor)
            assertEquals(3, factory.creations.get())
        }

    /** 시작 읽기가 오래 걸리는 사이 공유로 초안이 더해져도, 게시는 읽은 순서라 마지막 화면 목록이 새 목록이다. */
    @Test
    fun overlappingDraftListRefreshesPublishInReadOrder() =
        runBlocking(Dispatchers.Default) {
            val store = ReceiptDraftStore(tmp.newFolder())
            val first = store.create(DraftSource.Share, listOf(fixture(0)))
            val slowRead = CompletableDeferred<Unit>()
            val entered = CompletableDeferred<Unit>()
            var reads = 0
            val published = mutableListOf<List<String>>()
            val registry =
                DraftProcessors(
                    listDrafts = {
                        val snapshot = store.list()
                        if (++reads == 1) {
                            entered.complete(Unit)
                            slowRead.await() // 시작 읽기: 새 초안이 생기기 전에 읽은 목록을 들고 멈춘다
                        }
                        snapshot
                    },
                    create = { error("not used") },
                )
            val startup = launch { registry.refresh { synchronized(published) { published += it.map { d -> d.id } } } }
            entered.await()
            val second = store.create(DraftSource.Share, listOf(fixture(1)))
            val import = launch { registry.refresh { synchronized(published) { published += it.map { d -> d.id } } } }
            repeat(20) { yield() }
            slowRead.complete(Unit)
            startup.join()
            import.join()
            assertEquals(listOf(listOf(first.id), listOf(second.id, first.id)), published)
        }

    /** 한 처리기로 확인·직접 입력을 남긴 뒤 앱을 다시 연 것처럼 새 레지스트리·새 처리기로 읽어도 같은 확인이 남아 있다. */
    @Test
    fun confirmAndManualEntryAreDurableAcrossRestartWithOneWriter() =
        runBlocking(Dispatchers.Default) {
            val store = ReceiptDraftStore(tmp.newFolder())
            val draft = store.create(DraftSource.Share, listOf(fixture(0), fixture(9)))
            val factory = GatedFactory(store, TruthRecognizer())
            val registry = DraftProcessors({ store.list() }, factory::create)
            val processors = listOf(async { registry.acquire(draft) }, async { registry.acquire(draft) }).map { it.await() }
            val processor = processors.first()
            assertTrue(processors.all { it === processor })
            processor.run()
            val ready =
                processor
                    .snapshot()
                    .items
                    .single { it.state == ItemState.Ready }
                    .id
            val failed =
                processor
                    .snapshot()
                    .items
                    .single { it.state == ItemState.Failed }
                    .id
            val proposal = processor.proposal(ready)
            processor.confirm(ready, proposal.fields.allowed()!!, proposal.suggestedMaskLineIds.toSet())
            val manual = AllowedReceiptFields("2026-11-08", 1760, "JPY", "ゆきみ茶屋")
            processor.confirmManual(failed, manual)

            val restarted = DraftProcessors({ store.list() }, GatedFactory(store, TruthRecognizer())::create)
            val reopened = restarted.acquire(restarted.refresh { }.single())
            val items = reopened.snapshot().items.associateBy { it.id }
            assertEquals(ItemState.Confirmed, items.getValue(ready).state)
            assertEquals(proposal.fields.allowed()!!, items.getValue(ready).confirmed?.fields)
            assertEquals(ItemState.Confirmed, items.getValue(failed).state)
            assertEquals(manual, items.getValue(failed).confirmed?.fields)
            assertEquals(store.loadProcessing(draft.id), reopened.snapshot())
            assertEquals(listOf(ready), reopened.outboundReceipts().map { it.receipt.itemId })
        }

    // 가림 적용 검증(#129): 확인할 때 올릴 사본의 픽셀로 본다. 바이트·메타데이터 차이에 기대지 않는다.

    private fun processor(
        store: ReceiptDraftStore,
        flattener: ReceiptFlattener,
    ) = ReceiptProcessor(store, store.list().single(), TruthRecognizer(), flattener)

    /** 정답에서 r01의 민감 상자(TEL, 카드 번호) 픽셀 사각형. */
    private fun sensitiveRects(): List<java.awt.Rectangle> =
        truths.getJSONObject(0).getJSONArray("sensitive").let { a ->
            (0 until a.length()).map {
                val r = a.getJSONObject(it).getJSONArray("rect")
                java.awt.Rectangle(r.getInt(0), r.getInt(1), r.getInt(2) - r.getInt(0), r.getInt(3) - r.getInt(1))
            }
        }

    private fun png(image: java.awt.image.BufferedImage) = ByteArrayOutputStream().also { ImageIO.write(image, "png", it) }.toByteArray()

    /** 확인이 MaskNotPainted로 거절되고, 사본도 확인 상태도 남지 않고, 경계는 아무것도 내보내지 않는다. */
    private suspend fun assertRefused(
        store: ReceiptDraftStore,
        processor: ReceiptProcessor,
        id: String,
    ) {
        val proposal = processor.proposal(id)
        try {
            processor.confirm(id, proposal.fields.allowed()!!, proposal.suggestedMaskLineIds.toSet())
            fail("unpainted mask must be refused at confirm")
        } catch (e: ProcessorException) {
            assertEquals(ProcessorError.MaskNotPainted, e.error)
        }
        val draftId = processor.draftId
        assertEquals(
            ItemState.Ready,
            store
                .loadProcessing(draftId)!!
                .items
                .single { it.id == id }
                .state,
        )
        assertFalse("사본을 쓰지 않는다", store.artifactFile(draftId, "$id.png").exists())
        assertTrue(processor.outboundReceipts().isEmpty())
    }

    /**
     * 가림 0곳인 장(PDF 쪽처럼 사본이 원본 바이트와 같다)은 정상 장과 함께 나간다. 예전에는 Android 경계가
     * artifact_equals_original로 묶음 전체를 거절했다(#126). 정상 가림도 픽셀 검증을 지난다.
     */
    @Test
    fun maskFreePageLeavesWithMaskedPagesEvenWhenItsCopyEqualsTheOriginal() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            val draft = store.create(DraftSource.Share, listOf(fixture(0), fixture(1)))
            val samePixels =
                ReceiptFlattener { original, shapes ->
                    val image = ImageIO.read(original)
                    if (shapes(image.width, image.height).isEmpty()) original.readBytes() else JvmFlattener.flatten(original, shapes)
                }
            val processor = processor(store, samePixels)
            processor.run()
            val (masked, free) = processor.snapshot().items.map { it.id }
            // 메타데이터 없는 PNG 쪽 그림처럼 원본에서 보조 청크를 뺀다(제안을 만든 뒤라 OCR 대역과 상관없다).
            val page = store.photoFile(draft.id, draft.photos[1].name)
            page.writeBytes(PngChunks.stripAncillary(page.readBytes()))

            val maskedProposal = processor.proposal(masked)
            assertTrue(maskedProposal.suggestedMaskLineIds.isNotEmpty())
            processor.confirm(masked, maskedProposal.fields.allowed()!!, maskedProposal.suggestedMaskLineIds.toSet())
            val freeReceipt = processor.confirm(free, processor.proposal(free).fields.allowed()!!, emptySet())
            assertArrayEquals(
                "가림 0곳 사본은 원본과 같은 바이트",
                page.readBytes(),
                store.artifactFile(draft.id, freeReceipt.artifactFileName!!).readBytes(),
            )
            assertEquals(listOf(masked, free), processor.outboundReceipts().map { it.receipt.itemId })
        }

    /** 확인한 첫 장을 이전 판(main)이 저장한 형식으로 바꾼다: 검증 표시가 없고, 사본은 [copy], 해시는 그 바이트에 맞다. */
    private fun storeAsEarlierConfirmation(
        root: java.io.File,
        store: ReceiptDraftStore,
        draftId: String,
        receipt: app.nonanona.feature.receiptimport.ConfirmedReceipt,
        copy: ByteArray,
    ) {
        store.artifactFile(draftId, receipt.artifactFileName!!).writeBytes(copy)
        val file = java.io.File(java.io.File(java.io.File(root, "drafts"), draftId), "processing.json")
        val json = org.json.JSONObject(file.readText())
        val items = json.getJSONArray("items")
        for (i in 0 until items.length()) {
            val item = items.getJSONObject(i)
            if (item.getString("id") != receipt.itemId) continue
            item.remove("needsReconfirm")
            item.getJSONObject("confirmed").apply {
                remove("maskVerified")
                put("artifactSha256", ProposalBuilder.sha256Hex(copy))
            }
        }
        file.writeText(json.toString())
    }

    /** 처리기를 다시 열고(앱을 다시 연 것처럼) 이전 판 확인분 정리가 끝나게 돌린다. */
    private suspend fun reopen(store: ReceiptDraftStore) = processor(store, TruthRecognizer()).also { it.run() }

    /**
     * OCR 제안이 놓친 번호를 수동 띠로 가려 확인한 이전 판 확인분(#129, ADR-0019). 사본이 원본 위에 가림을 칠했으므로 되돌리지 않고
     * 같은 사본·해시·요청 키로 나간다. 되돌려 다시 열면 띠가 사라져 가림 0곳으로 돌아오던 문제를 막는다.
     */
    @Test
    fun earlierConfirmationWithAHandDrawnBandLeavesUnchanged() =
        runBlocking {
            val root = tmp.newFolder()
            val store = ReceiptDraftStore(root)
            val draft = store.create(DraftSource.Share, listOf(fixture(0)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            val id =
                processor
                    .snapshot()
                    .items
                    .single()
                    .id
            val band = MaskRegion.of("band-1", topPercent = 70, heightPercent = 10)
            val old = processor.confirm(id, processor.proposal(id).fields.allowed()!!, emptySet(), listOf(band))
            val copy = store.artifactFile(draft.id, old.artifactFileName!!).readBytes()
            storeAsEarlierConfirmation(root, store, draft.id, old, copy)

            val reopened = reopen(store)
            val item = reopened.snapshot().items.single()
            assertEquals(ItemState.Confirmed, item.state)
            assertFalse(item.needsReconfirm)
            assertTrue(item.confirmed!!.earlierAccepted)
            val out = reopened.outboundReceipts().single()
            assertArrayEquals("같은 사본", copy, out.artifactPng)
            assertEquals("같은 해시", old.artifactSha256, out.artifactSha256)
            assertEquals(old.fields, out.receipt.fields)
            val room =
                app.nonanona.feature.trip
                    .TripId("trip-synthetic")
            assertEquals(
                "같은 요청 키",
                app.nonanona.feature.trip.ReceiptExpenseUpload
                    .requestId(room, old.artifactSha256!!),
                app.nonanona.feature.trip.ReceiptExpenseUpload
                    .requestId(room, out.artifactSha256),
            )
        }

    /**
     * 예전 크기 규칙(긴 변 상한이 지금과 다름)으로 수동 띠를 구운 이전 판 확인분은 사본과 지금 원본의 크기가 달라 픽셀로 비교할 수 없다.
     * 되돌리지 않고 main과 같은 수준으로 같은 사본·해시를 내보낸다(ADR-0019). 되돌리면 띠가 있던 사본을 지우고 가림 0곳으로 열린다.
     */
    @Test
    fun earlierConfirmationBakedAtAnOldSizeLeavesUnchanged() =
        runBlocking {
            val root = tmp.newFolder()
            val store = ReceiptDraftStore(root)
            val draft = store.create(DraftSource.Share, listOf(fixture(0)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            val id =
                processor
                    .snapshot()
                    .items
                    .single()
                    .id
            val old = processor.confirm(id, processor.proposal(id).fields.allowed()!!, emptySet())
            val source = ImageIO.read(store.photoFile(draft.id, draft.photos[0].name))
            val small = java.awt.image.BufferedImage(source.width / 2, source.height / 2, java.awt.image.BufferedImage.TYPE_INT_RGB)
            small.createGraphics().apply {
                drawImage(source, 0, 0, small.width, small.height, null)
                color = Color.BLACK
                fillRect(0, small.height * 7 / 10, small.width, small.height / 10)
                dispose()
            }
            val copy = ByteArrayOutputStream().also { ImageIO.write(small, "png", it) }.toByteArray()
            storeAsEarlierConfirmation(root, store, draft.id, old, copy)

            val reopened = reopen(store)
            val item = reopened.snapshot().items.single()
            assertEquals(ItemState.Confirmed, item.state)
            assertFalse(item.needsReconfirm)
            assertTrue("사본을 지우지 않는다", store.artifactFile(draft.id, old.artifactFileName!!).isFile)
            val out = reopened.outboundReceipts().single()
            assertArrayEquals("같은 사본", copy, out.artifactPng)
            assertEquals("같은 해시", ProposalBuilder.sha256Hex(copy), out.artifactSha256)
            assertEquals(old.fields, out.receipt.fields)
        }

    /** 원본을 읽지 못하면 사본이 원본과 같은지 알 수 없다. 되돌리지 않고 main과 같은 수준으로 같은 사본을 내보낸다(ADR-0019). */
    @Test
    fun earlierConfirmationWithAnUnreadableOriginalLeavesUnchanged() =
        runBlocking {
            val root = tmp.newFolder()
            val store = ReceiptDraftStore(root)
            val draft = store.create(DraftSource.Share, listOf(fixture(0)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            val id =
                processor
                    .snapshot()
                    .items
                    .single()
                    .id
            val old = processor.confirm(id, processor.proposal(id).fields.allowed()!!, emptySet())
            val copy = store.artifactFile(draft.id, old.artifactFileName!!).readBytes()
            storeAsEarlierConfirmation(root, store, draft.id, old, copy)
            assertTrue(store.photoFile(draft.id, draft.photos[0].name).delete())

            val reopened = reopen(store)
            assertEquals(
                ItemState.Confirmed,
                reopened
                    .snapshot()
                    .items
                    .single()
                    .state,
            )
            val out = reopened.outboundReceipts().single()
            assertArrayEquals("같은 사본", copy, out.artifactPng)
            assertEquals(old.artifactSha256, out.artifactSha256)
        }

    /**
     * 원본 파일과 바이트가 같은 이전 판 사본은 지금 굽기·디코드가 원본을 풀지 못해도 되돌리고 내보내지 않는다(main은 같은 바이트를
     * artifact_equals_original로 막았다). 이전 확인분은 main보다 덜 보호하지 않는다(ADR-0019).
     */
    @Test
    fun earlierCopyEqualToAnUndecodableOriginalReturnsForReview() =
        runBlocking {
            val root = tmp.newFolder()
            val store = ReceiptDraftStore(root)
            val draft = store.create(DraftSource.Share, listOf(fixture(0)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            val id =
                processor
                    .snapshot()
                    .items
                    .single()
                    .id
            val old = processor.confirm(id, processor.proposal(id).fields.allowed()!!, emptySet())
            val photo = store.photoFile(draft.id, draft.photos[0].name)
            val broken = photo.readBytes().copyOfRange(0, 33) + ByteArray(4096) { -1 }
            photo.writeBytes(broken)
            assertTrue("원본을 풀지 못한다", runCatching { JvmFlattener.flatten(photo) { _, _ -> emptyList() } }.isFailure)
            storeAsEarlierConfirmation(root, store, draft.id, old, broken)

            val reopened = reopen(store)
            val item = reopened.snapshot().items.single()
            assertEquals(ItemState.Ready, item.state)
            assertTrue(item.needsReconfirm)
            assertFalse("사본은 버린다", store.artifactFile(draft.id, old.artifactFileName!!).exists())
            assertEquals(emptyList<String>(), reopened.outboundReceipts().map { it.receipt.itemId })
            val review = reopened.review(id)!!
            assertEquals("확인한 값 그대로", old.fields.date, review.date)
            assertEquals(ReviewForm.amountText(old.fields.amountMinor, old.fields.currency), review.amount)
        }

    /** 가게 이름을 일부러 비워 확인한 이전 판 확인분은 값이 OCR 기본값으로 바뀌지 않고 그대로 나간다(서버 요청 키 충돌 없음). */
    @Test
    fun earlierConfirmationWithAnEmptyMerchantLeavesUnchanged() =
        runBlocking {
            val root = tmp.newFolder()
            val store = ReceiptDraftStore(root)
            val draft = store.create(DraftSource.Share, listOf(fixture(0)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            val id =
                processor
                    .snapshot()
                    .items
                    .single()
                    .id
            val proposal = processor.proposal(id)
            assertTrue(proposal.fields.merchant != null)
            val old = processor.confirm(id, proposal.fields.allowed()!!.copy(merchant = null), proposal.suggestedMaskLineIds.toSet())
            storeAsEarlierConfirmation(root, store, draft.id, old, store.artifactFile(draft.id, old.artifactFileName!!).readBytes())

            val out = reopen(store).outboundReceipts().single()
            assertEquals(null, out.receipt.fields.merchant)
            assertEquals(old.fields, out.receipt.fields)
            assertEquals(old.artifactSha256, out.artifactSha256)
        }

    /**
     * 사본 픽셀이 원본과 같은 이전 판 확인분은 가림 0곳이었는지 칠해지지 않았는지 알 수 없어 나가지 않는다. 그 장만 확인 전으로 돌아가고
     * (사본 삭제, 확인한 값은 빈 가게 이름까지 그대로 검토 입력에, 저장돼 있지 않은 가림 선택은 비움) 다른 장은 나간다.
     * 고치지 않고 다시 확인하면 같은 사본이라 같은 요청 키다.
     */
    @Test
    fun earlierConfirmationWithoutPaintReturnsForReviewKeepingValues() =
        runBlocking {
            val root = tmp.newFolder()
            val store = ReceiptDraftStore(root)
            val draft = store.create(DraftSource.Share, listOf(fixture(0), fixture(1)))
            val processor = processor(store, TruthRecognizer())
            processor.run()
            val (bare, masked) = processor.snapshot().items.map { it.id }
            val bareFields =
                processor
                    .proposal(bare)
                    .fields
                    .allowed()!!
                    .copy(merchant = null)
            val bareOld = processor.confirm(bare, bareFields, emptySet())
            val maskedProposal = processor.proposal(masked)
            val maskedOld = processor.confirm(masked, maskedProposal.fields.allowed()!!, maskedProposal.suggestedMaskLineIds.toSet())
            val unpainted = JvmFlattener.flatten(store.photoFile(draft.id, draft.photos[0].name)) { _, _ -> emptyList() }
            storeAsEarlierConfirmation(root, store, draft.id, bareOld, unpainted)
            storeAsEarlierConfirmation(
                root,
                store,
                draft.id,
                maskedOld,
                store.artifactFile(draft.id, maskedOld.artifactFileName!!).readBytes(),
            )

            val reopened = reopen(store)
            val returned = reopened.snapshot().items.first { it.id == bare }
            assertEquals(ItemState.Ready, returned.state)
            assertTrue(returned.needsReconfirm)
            assertEquals(1, reopened.snapshot().reconfirmCount)
            assertFalse("사본은 버린다", store.artifactFile(draft.id, bareOld.artifactFileName!!).exists())
            assertEquals("다른 장은 나간다", listOf(masked), reopened.outboundReceipts().map { it.receipt.itemId })

            val review = reopened.review(bare)!!
            assertEquals("", review.merchant)
            assertEquals(emptyList<Int>(), review.maskLineIds)
            val resolved = review.resolved(reopened.proposal(bare))
            val fields =
                (
                    ReviewForm.validate(
                        resolved.date,
                        resolved.amount,
                        resolved.currency,
                        resolved.merchant,
                    ) as Validation.Valid
                ).fields
            assertEquals("확인한 값 그대로(빈 가게 이름 포함)", bareFields, fields)
            assertTrue(resolved.maskLineIds.isEmpty())

            val again = reopened.confirm(bare, fields, resolved.maskLineIds)
            assertTrue(again.maskVerified)
            assertEquals("고치지 않고 다시 확인하면 같은 사본·요청 키", ProposalBuilder.sha256Hex(unpainted), again.artifactSha256)
            assertEquals(0, reopened.snapshot().reconfirmCount)
            assertEquals(listOf(bare, masked), reopened.outboundReceipts().map { it.receipt.itemId })
        }

    /**
     * 가림을 칠하지 않은 사본이 원본과 메타데이터(sBIT 같은 보조 청크)만 다르다. 바이트로는 원본과 달라 예전 경계를 지났다.
     * 픽셀로는 가림이 없어 확인에서 거절한다.
     */
    @Test
    fun unpaintedCopyThatDiffersOnlyInMetadataIsRefused() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            val draft = store.create(DraftSource.Share, listOf(fixture(0)))
            val processor = processor(store, ReceiptFlattener { original, _ -> original.readBytes() })
            processor.run()
            val id =
                processor
                    .snapshot()
                    .items
                    .single()
                    .id
            val photo = store.photoFile(draft.id, draft.photos[0].name)
            val stripped = PngChunks.stripAncillary(photo.readBytes())
            val sBit = byteArrayOf(0, 0, 0, 3, 's'.code.toByte(), 'B'.code.toByte(), 'I'.code.toByte(), 'T'.code.toByte(), 8, 8, 8)
            val crc =
                java.util.zip
                    .CRC32()
                    .apply { update(sBit, 4, 7) }
                    .value
            val withSBit =
                stripped.copyOfRange(0, 33) + sBit +
                    java.nio.ByteBuffer
                        .allocate(4)
                        .putInt(crc.toInt())
                        .array() +
                    stripped.copyOfRange(33, stripped.size)
            photo.writeBytes(withSBit)
            assertEquals(listOf("IHDR", "sBIT"), PngChunks.names(withSBit).take(2))
            assertFalse("바이트로는 원본과 다르다", PngChunks.stripAncillary(withSBit).contentEquals(withSBit))
            assertRefused(store, processor, id)
        }

    /** 민감 상자 하나의 가운데가 원본 픽셀로 남은 사본(일부만 칠함)은 거절한다. */
    @Test
    fun partlyPaintedCopyIsRefused() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            store.create(DraftSource.Share, listOf(fixture(0)))
            val hole = sensitiveRects().last().let { java.awt.Rectangle(it.x + it.width / 2 - 6, it.y + it.height / 2 - 3, 12, 6) }
            val partly =
                ReceiptFlattener { original, shapes ->
                    val source = ImageIO.read(original)
                    val image = ImageIO.read(JvmFlattener.flatten(original, shapes).inputStream())
                    for (y in hole.y until hole.y + hole.height) {
                        for (x in hole.x until hole.x + hole.width) {
                            image.setRGB(
                                x,
                                y,
                                source.getRGB(x, y),
                            )
                        }
                    }
                    png(image)
                }
            val processor = processor(store, partly)
            processor.run()
            assertRefused(
                store,
                processor,
                processor
                    .snapshot()
                    .items
                    .single()
                    .id,
            )
        }

    /** 같은 가림을 아래로 40픽셀 어긋나게 칠한 사본은 거절한다. */
    @Test
    fun copyPaintedInTheWrongPlaceIsRefused() =
        runBlocking {
            val store = ReceiptDraftStore(tmp.newFolder())
            store.create(DraftSource.Share, listOf(fixture(0)))

            fun shifted(shape: MaskShape): MaskShape =
                when (shape) {
                    is MaskShape.Rect -> shape.copy(top = shape.top + 40, bottom = shape.bottom + 40)
                    is MaskShape.Quad -> shape.copy(ys = shape.ys.map { it + 40 })
                    is MaskShape.Restore -> MaskShape.Restore(shifted(shape.area))
                }
            val processor =
                processor(
                    store,
                    ReceiptFlattener {
                        original,
                        shapes,
                        ->
                        JvmFlattener.flatten(original) { w, h -> shapes(w, h).map(::shifted) }
                    },
                )
            processor.run()
            assertRefused(
                store,
                processor,
                processor
                    .snapshot()
                    .items
                    .single()
                    .id,
            )
        }
}
