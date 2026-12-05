package app.nonanona.feature.receiptimport

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.cancellation.CancellationException

/**
 * 초안 하나의 사진들을 기기 안에서 읽는다. 동시에 최대 [limit]장(기본 2)만 처리하고,
 * 상태 변화는 디스크에 먼저 쓴 뒤 [onChange]로 알린다. 만들 때 처리 도중 끝난 사진을 대기열로 되돌린다.
 * native-batch-import 실험의 BatchEngine을 초안 저장소와 코루틴에 맞게 옮겼다.
 */
class ReceiptProcessor(
    private val store: ReceiptDraftStore,
    draft: ReceiptDraft,
    private val recognizer: ReceiptRecognizer,
    private val flattener: ReceiptFlattener,
    private val limit: Int = 2,
    private val hooks: ProcessingHooks = ProcessingHooks(),
    /**
     * 읽은 뒤 제안한 가림으로 사본을 한 번 구워 같은 엔진으로 다시 읽고, 민감 형식 문자열이 나오면 "가림 확인 필요"로 둔다.
     * 사진마다 OCR이 두 번이 된다. 앱은 켜고, OCR 호출 수를 세는 시험은 끈다.
     */
    private val maskRecheck: Boolean = false,
    private val dispatcher: CoroutineDispatcher = Dispatchers.Default,
    private val onChange: (ProcessingManifest) -> Unit = {},
) {
    val draftId: String = draft.id
    private val mutex = Mutex()
    private val running = AtomicBoolean(false)
    private var manifest: ProcessingManifest
    private var inFlight = 0
    private val savedRevisions = mutableMapOf<String, Long>()
    var peakInFlight = 0
        private set

    init {
        val loaded =
            store.loadProcessing(draft.id) ?: ProcessingManifest(
                draftId = draft.id,
                items =
                    draft.photos.mapIndexed { index, file ->
                        ProcessingItem(file.nameWithoutExtension, index + 1, file.name, ItemState.Queued)
                    },
            )
        val recovered = loaded.items.count { it.state == ItemState.Processing }
        manifest =
            loaded.copy(
                items = loaded.items.map { if (it.state == ItemState.Processing) it.copy(state = ItemState.Queued) else it },
                recoveredCount = loaded.recoveredCount + recovered,
            )
        store.saveProcessing(manifest)
    }

    private var earlierSettled = false

    /**
     * 가림 검증 표시 없이 저장된 이전 판 확인분(#129, ADR-0019)을 한 번 정리한다. 사본이 해시와 맞고, 읽은 원본 파일과 바이트가 같거나
     * 같은 원본을 지금 규칙으로 가림 없이 구운 것과 픽셀까지 같을 때만, 가림 0곳이었는지 칠해지지 않았는지 알 수 없어 확인 전으로
     * 되돌린다. 확인한 값(빈 가게 이름 포함)은 검토 입력으로 남기고, 저장돼 있지 않은 가림 선택은 비운다. 사본은 지운다. 픽셀이 다르거나
     * 비교할 수 없으면(크기가 다름, 원본·사본을 읽거나 풀지 못함) main과 같은 수준으로 받아들여 [ConfirmedReceipt.earlierAccepted]만 남긴다. 사용자의 가림·값·사본·해시·요청 키는
     * 그대로이고, 해시·청크는 반출 경계가 main처럼 다시 본다. [mutex] 안에서 부른다.
     */
    private suspend fun settleEarlierConfirmations() {
        if (earlierSettled) return
        val earlier =
            manifest.items.filter {
                it.state == ItemState.Confirmed &&
                    it.confirmed?.let { c -> !c.isManualEntry && !c.mayLeaveDevice } == true
            }
        if (earlier.isNotEmpty()) {
            val unpainted = runInterruptible(dispatcher) { earlier.filter(::sameAsOriginal).map { it.id }.toSet() }
            for (item in earlier.filter { it.id in unpainted }) {
                val fields = item.confirmed!!.fields
                val review =
                    ReviewDraft(
                        date = fields.date,
                        amount = ReviewForm.amountText(fields.amountMinor, fields.currency),
                        currency = fields.currency,
                        merchant = fields.merchant ?: "",
                        maskLineIds = emptyList(),
                    )
                store.writeAtomic(store.reviewFile(draftId, item.id), review.toJson().toByteArray())
            }
            val earlierIds = earlier.map { it.id }.toSet()
            val next =
                manifest.copy(
                    items =
                        manifest.items.map { item ->
                            when {
                                item.id in unpainted -> item.copy(state = ItemState.Ready, confirmed = null, needsReconfirm = true)
                                item.id in earlierIds -> item.copy(confirmed = item.confirmed!!.copy(earlierAccepted = true))
                                else -> item
                            }
                        },
                )
            store.saveProcessing(next)
            manifest = next
            onChange(manifest)
            for (item in earlier.filter { it.id in unpainted }) {
                store.artifactFile(draftId, item.confirmed!!.artifactFileName!!).delete()
            }
        }
        earlierSettled = true
    }

    /**
     * 이전 판 확인분의 사본이 해시와 맞고 원본과 같다고 확인됐는지. 읽은 원본 파일과 바이트가 같으면 풀지 않고 같다(main이 막던 경우다).
     * 아니면 픽셀로 비교한다. 읽거나 풀거나 비교하지 못하면 거짓이다.
     */
    private fun sameAsOriginal(item: ProcessingItem): Boolean =
        runCatching {
            val c = item.confirmed!!
            val copy = store.artifactFile(draftId, c.artifactFileName!!).readBytes()
            val photo = store.photoFile(draftId, item.photoFileName)
            ProposalBuilder.sha256Hex(copy) == c.artifactSha256 &&
                (
                    photo.readBytes().contentEquals(copy) ||
                        MaskPaint.samePixels(MaskedArtifact.flatten(flattener, photo) { _, _ -> emptyList() }.pngBytes, copy)
                )
        }.getOrDefault(false)

    suspend fun snapshot(): ProcessingManifest = mutex.withLock { manifest }

    /**
     * 제안한 가림으로 미리보기와 같은 굽기 함수로 사본을 만들어 다시 읽는다. 사본은 초안 폴더 안 숨김 임시 파일로만 잠깐 두고 지운다
     * (엔진이 파일을 읽는다). 다시 읽기에 실패해도 확인 필요로 둔다.
     */
    private suspend fun recheck(
        file: java.io.File,
        proposal: OcrProposal,
    ): OcrProposal {
        val (width, height) = proposal.ocr.pixelWidth to proposal.ocr.pixelHeight
        val suggested = proposal.suggestedMaskLineIds.toSet()
        val shapes = Masking.shapes(proposal.ocr.lines, suggested, suggested, width, height)
        val leaked =
            try {
                runInterruptible(dispatcher) {
                    val temp = java.io.File(file.parentFile, ".recheck-${file.nameWithoutExtension}.png")
                    try {
                        temp.writeBytes(
                            MaskedArtifact
                                .flatten(flattener, file) { w, h ->
                                    Masking.shapes(proposal.ocr.lines, suggested, suggested, w, h)
                                }.pngBytes,
                        )
                        rereadLeaks(proposal, shapes, recognizer.recognize(temp))
                    } finally {
                        temp.delete()
                    }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                true
            }
        return if (leaked) proposal.copy(maskCheck = proposal.maskCheck.with(MaskDoubt.Reread)) else proposal
    }

    /** 대기 중인 사진을 모두 처리할 때까지 돌고 끝난다. 이미 돌고 있으면 바로 돌아온다. */
    suspend fun run() {
        if (!running.compareAndSet(false, true)) return
        try {
            mutex.withLock { settleEarlierConfirmations() }
            coroutineScope { repeat(limit) { launch { work() } } }
        } finally {
            running.set(false)
        }
    }

    private suspend fun work() {
        while (true) {
            val item = mutex.withLock { claimNext() } ?: return
            val result =
                try {
                    if (hooks.delayMillisPerItem > 0) delay(hooks.delayMillisPerItem)
                    if (hooks.failFirstAttemptAtPosition == item.position && item.attempts == 1) {
                        throw ProcessingException(ProcessingFailure.RecognitionError)
                    }
                    val file = store.photoFile(draftId, item.photoFileName)
                    val made = ProposalBuilder.make(runInterruptible(dispatcher) { recognizer.recognize(file) })
                    val proposal =
                        (if (hooks.dropSuggestionsAtPosition == item.position) made.copy(suggestedMaskLineIds = emptyList()) else made)
                            .let { if (hooks.dropDateAtPosition == item.position) it.copy(fields = it.fields.copy(date = null)) else it }
                    Result.success(if (maskRecheck) recheck(file, proposal) else proposal)
                } catch (e: CancellationException) {
                    // 디스크에는 Processing으로 남는다. 다음에 처리기를 만들 때 대기열로 돌아간다.
                    throw e
                } catch (e: ProcessingException) {
                    Result.failure(e)
                } catch (e: Exception) {
                    Result.failure(ProcessingException(ProcessingFailure.RecognitionError))
                }
            mutex.withLock { finish(item.id, result) }
        }
    }

    /** 실패한 사진 하나만 대기열로 되돌린다. 다른 사진은 건드리지 않는다. 처리하려면 [run]을 부른다. */
    suspend fun retry(id: String) =
        mutex.withLock {
            val item = find(id, ItemState.Failed)
            replace(item.copy(state = ItemState.Queued, failure = null))
        }

    /** 기기 안 검토 화면에서만 쓰는 제안(OCR 전문 포함). */
    suspend fun proposal(id: String): OcrProposal =
        mutex.withLock {
            find(id, ItemState.Ready, ItemState.Confirmed)
            OcrProposal.fromJson(store.proposalFile(draftId, id).readText())
        }

    /** 검토 중인 입력(값·가림). 확인하면 지운다. 기기 안 초안 폴더에만 있다. */
    suspend fun review(id: String): ReviewDraft? =
        mutex.withLock {
            find(id, ItemState.Queued, ItemState.Processing, ItemState.Ready, ItemState.Failed)
            store.reviewFile(draftId, id).takeIf { it.isFile }?.let { ReviewDraft.fromJson(it.readText()) }
        }

    /**
     * 고칠 때마다 원자적으로 쓴다. 다시 읽는 중에도(직접 입력하던 값) 쓸 수 있고, 확인한 사진은 고칠 수 없다.
     * [revision]을 주면 이미 쓴 것보다 오래된 입력은 쓰지 않는다. 쓰지 못하면 던지고, 디스크에는 마지막으로 쓴 입력이 남는다.
     */
    suspend fun saveReview(
        id: String,
        review: ReviewDraft,
        revision: Long? = null,
    ) = mutex.withLock {
        find(id, ItemState.Queued, ItemState.Processing, ItemState.Ready, ItemState.Failed)
        val saved = savedRevisions[id]
        if (revision != null && saved != null && revision <= saved) return@withLock
        store.writeAtomic(store.reviewFile(draftId, id), review.toJson().toByteArray())
        if (revision != null) savedRevisions[id] = revision
    }

    /** 확인하면 만들어질 가린 사본을 보여 주기 위한 미리보기. 같은 굽기 함수를 쓰지만 디스크에 쓰지 않는다. */
    suspend fun preview(
        id: String,
        maskLineIds: Set<Int>,
        regions: List<MaskRegion>,
    ): MaskPreview =
        mutex.withLock {
            val item = find(id, ItemState.Ready)
            MaskPreview(flatten(item, maskLineIds, regions).pngBytes, maskLineIds.size + regions.size)
        }

    /**
     * 가림을 픽셀에 굽는 유일한 경로. 사용자가 값과 가림을 확인했을 때만 부른다.
     * 가림은 고른 OCR 줄과 사용자가 더한 띠(regions, OCR이 찾지 못한 곳)다.
     */
    suspend fun confirm(
        id: String,
        fields: AllowedReceiptFields,
        maskLineIds: Set<Int>,
        regions: List<MaskRegion> = emptyList(),
    ): ConfirmedReceipt =
        mutex.withLock {
            val item = find(id, ItemState.Ready)
            check(fields)
            val shapes = shapes(item, maskLineIds, regions)
            val artifact =
                runInterruptible(dispatcher) {
                    val photo = store.photoFile(draftId, item.photoFileName)
                    if (hooks.unpaintedMaskAtPosition == item.position) {
                        MaskedArtifact.flatten(flattener, photo) { _, _ -> emptyList() }
                    } else {
                        MaskedArtifact.flatten(flattener, photo, shapes)
                    }
                }
            // 올릴 바이트 그대로 디코드해 칠할 가림이 칠해졌는지 본다. 해시를 여기서 고정하므로 경계는 같은 바이트만 보낸다.
            if (!runInterruptible(dispatcher) { MaskPaint.isPainted(artifact.pngBytes, shapes) }) {
                throw ProcessorException(ProcessorError.MaskNotPainted)
            }
            val fileName = "$id.png"
            val artifactFile = store.artifactFile(draftId, fileName)
            store.writeAtomic(artifactFile, artifact.pngBytes)
            val receipt = ConfirmedReceipt(id, fields, fileName, artifact.sha256, maskVerified = true)
            try {
                commit(item.copy(state = ItemState.Confirmed, confirmed = receipt, needsReconfirm = false))
            } catch (e: ReceiptStorageException) {
                // 확인 상태를 디스크에 쓰지 못했다. 사본을 지우고 확인 전 상태(검토 입력 포함)를 그대로 둔다.
                artifactFile.delete()
                throw e
            }
            // 확인이 디스크에 남은 뒤에만 검토 입력을 지운다.
            store.reviewFile(draftId, id).delete()
            receipt
        }

    /** 읽지 못한 사진에 사용자가 값을 직접 입력해 확인한다. 사본을 만들지 않으므로 사진은 기기 밖으로 나가지 않는다. */
    suspend fun confirmManual(
        id: String,
        fields: AllowedReceiptFields,
    ): ConfirmedReceipt =
        mutex.withLock {
            val item = find(id, ItemState.Failed)
            check(fields)
            val receipt = ConfirmedReceipt(id, fields, null, null)
            commit(item.copy(state = ItemState.Confirmed, failure = null, confirmed = receipt))
            store.reviewFile(draftId, id).delete()
            receipt
        }

    /** 확인한 사진의 가린 사본(기기 안). 검토 화면이 확인한 결과를 보여 줄 때만 쓴다. */
    suspend fun confirmedArtifact(id: String): ByteArray? =
        mutex.withLock {
            val name = find(id, ItemState.Confirmed).confirmed?.artifactFileName ?: return@withLock null
            store.artifactFile(draftId, name).readBytes()
        }

    /**
     * 확인한 영수증(가린 사본이 있는 것)의 품목별 나누기 계획. 저장한 파일이 **없을 때만** 제안의 OCR 위치로 새로 만든다(쓰지는 않는다).
     * 파일이 있는데 읽지 못하면 [ReceiptReadException], 풀 수 없거나 확인한 합계·통화와 다르면
     * [ProcessorError.ItemPlanInvalid]를 던진다. 어느 쪽도 OCR로 새로 만들지 않아, 다음 저장이 사용자가 고친 계획을 덮지 않는다.
     * 소수 자릿수가 있는 통화는 null. OCR 글자·품목 이름을 담으므로 기기 안에서만 쓴다.
     */
    suspend fun itemPlan(id: String): ItemPlan? =
        mutex.withLock {
            val receipt = find(id, ItemState.Confirmed).confirmed?.takeUnless { it.isManualEntry } ?: return@withLock null
            store.readIfPresent(store.itemPlanFile(draftId, id))?.let { text ->
                val plan =
                    runCatching { ItemPlan.fromJson(text) }
                        .getOrNull()
                        ?.takeIf { it.receiptTotalMinor == receipt.fields.amountMinor && it.currency == receipt.fields.currency }
                        ?: throw ProcessorException(ProcessorError.ItemPlanInvalid)
                return@withLock plan
            }
            ItemPlan.seed(receipt.fields, OcrProposal.fromJson(store.proposalFile(draftId, id).readText()).ocr)
        }

    /**
     * 고칠 때마다 원자적으로 쓴다. [revision]이 이미 쓴 것보다 오래되면 쓰지 않는다(늦게 도착한 옛 입력이 새 입력을 덮지 않게).
     * 영수증 합계·통화가 확인한 값과 다르면 쓰지 않는다. 쓰지 못하면 던지고, 디스크에는 마지막으로 쓴 계획이 남는다.
     */
    suspend fun saveItemPlan(
        id: String,
        plan: ItemPlan,
        revision: Long? = null,
    ) = mutex.withLock {
        val receipt = find(id, ItemState.Confirmed).confirmed
        if (receipt == null || receipt.isManualEntry || plan.receiptTotalMinor != receipt.fields.amountMinor ||
            plan.currency != receipt.fields.currency
        ) {
            throw ProcessorException(ProcessorError.InvalidFields)
        }
        val key = "items/$id"
        val saved = savedRevisions[key]
        if (revision != null && saved != null && revision <= saved) return@withLock
        store.writeAtomic(store.itemPlanFile(draftId, id), plan.toJson().toByteArray())
        if (revision != null) savedRevisions[key] = revision
    }

    private fun check(fields: AllowedReceiptFields) {
        val valid =
            ReviewForm.validate(
                fields.date,
                ReviewForm.amountText(fields.amountMinor, fields.currency),
                fields.currency,
                fields.merchant.orEmpty(),
            )
        if (valid !is Validation.Valid || valid.fields != fields) throw ProcessorException(ProcessorError.InvalidFields)
    }

    private suspend fun flatten(
        item: ProcessingItem,
        maskLineIds: Set<Int>,
        regions: List<MaskRegion>,
    ): MaskedArtifact {
        val shapes = shapes(item, maskLineIds, regions)
        return runInterruptible(dispatcher) { MaskedArtifact.flatten(flattener, store.photoFile(draftId, item.photoFileName), shapes) }
    }

    /** 저장한 픽셀 크기가 아니라 굽는(디코딩한) 크기로 투영한다(이전 디코딩 규칙의 초안도 같은 자리, B1). */
    private fun shapes(
        item: ProcessingItem,
        maskLineIds: Set<Int>,
        regions: List<MaskRegion>,
    ): (Int, Int) -> List<MaskShape> {
        val proposal = OcrProposal.fromJson(store.proposalFile(draftId, item.id).readText())
        return { width, height ->
            // 추천 밖에서 사용자가 켠 줄은 마지막 검정에 들어가 보존 상자 되돌림에 풀리지 않는다.
            Masking.shapes(proposal.ocr.lines, maskLineIds, proposal.suggestedMaskLineIds.toSet(), width, height) +
                Masking.regionRects(regions, width, height)
        }
    }

    /**
     * 기기 밖으로 보낼 수 있는 것: 가린 사본이 있는 확인한 영수증만. 가림 근거가 있고([ConfirmedReceipt.mayLeaveDevice], 이전 판 확인분은
     * 먼저 정리한다), 사본이 그때 해시와 같고, 허용한 PNG 청크만 있는지 다시 확인한다. 하나라도 어긋나면 아무것도 돌려주지 않는다.
     */
    suspend fun outboundReceipts(): List<OutboundReceipt> =
        mutex.withLock {
            settleEarlierConfirmations()
            manifest.items.mapNotNull { item ->
                val receipt = item.confirmed?.takeIf { item.state == ItemState.Confirmed } ?: return@mapNotNull null
                // 직접 입력한 값(사본 없음)은 이번 단계에서 기기 밖으로 보내지 않는다(서버가 사본 없는 지출을 받지 않는다).
                val fileName = receipt.artifactFileName ?: return@mapNotNull null
                val expected = receipt.artifactSha256 ?: return@mapNotNull null
                if (!receipt.mayLeaveDevice) throw BoundaryViolation("mask_unverified")
                val artifact = store.artifactFile(draftId, fileName)
                if (!artifact.isFile) throw BoundaryViolation("artifact_missing")
                val bytes = artifact.readBytes()
                if (ProposalBuilder.sha256Hex(bytes) != expected) throw BoundaryViolation("artifact_hash_mismatch")
                PngChunks.names(bytes).firstOrNull { it !in PngChunks.allowed }?.let {
                    throw BoundaryViolation("disallowed_png_chunk")
                }
                // 검사한 바이트를 그대로 넘긴다. 검사 뒤에 파일을 다시 읽지 않는다.
                OutboundReceipt(receipt, bytes, expected)
            }
        }

    /** 기기 밖으로 보낼 수 있는 직접 입력: 사본 없이 확인한 사진의 허용 필드만. 사진 파일은 읽지도 않는다. */
    suspend fun outboundManualEntries(): List<OutboundManualEntry> =
        mutex.withLock {
            manifest.items.sortedBy { it.position }.mapNotNull { item ->
                val receipt = item.confirmed?.takeIf { item.state == ItemState.Confirmed && it.isManualEntry } ?: return@mapNotNull null
                OutboundManualEntry(item.id, receipt.fields)
            }
        }

    private fun claimNext(): ProcessingItem? {
        val item = manifest.items.firstOrNull { it.state == ItemState.Queued } ?: return null
        val claimed = item.copy(state = ItemState.Processing, attempts = item.attempts + 1, failure = null)
        inFlight++
        peakInFlight = maxOf(peakInFlight, inFlight)
        replace(claimed)
        return claimed
    }

    private fun finish(
        id: String,
        result: Result<OcrProposal>,
    ) {
        inFlight--
        val item = manifest.items.first { it.id == id }
        val next =
            result.fold(
                onSuccess = { proposal ->
                    // 제안을 먼저, 상태를 나중에 쓴다. 그 사이에 끝나도 이 사진만 다시 읽는다.
                    runCatching {
                        store.writeAtomic(store.proposalFile(draftId, id), proposal.toJson().toByteArray())
                        item.copy(state = ItemState.Ready)
                    }.getOrElse { item.copy(state = ItemState.Failed, failure = ProcessingFailure.RecognitionError) }
                },
                onFailure = {
                    item.copy(
                        state = ItemState.Failed,
                        failure = (it as? ProcessingException)?.failure ?: ProcessingFailure.RecognitionError,
                    )
                },
            )
        replace(next)
    }

    private fun find(
        id: String,
        vararg states: ItemState,
    ): ProcessingItem {
        val item = manifest.items.firstOrNull { it.id == id } ?: throw ProcessorException(ProcessorError.ItemNotFound)
        if (item.state !in states) throw ProcessorException(ProcessorError.WrongState)
        return item
    }

    /** 확인처럼 되돌릴 수 없는 변화: 디스크에 먼저 쓰고, 성공했을 때만 메모리 상태를 바꾸고 알린다. */
    private fun commit(item: ProcessingItem) {
        val next = manifest.copy(items = manifest.items.map { if (it.id == item.id) item else it })
        store.saveProcessing(next)
        manifest = next
        onChange(manifest)
    }

    private fun replace(item: ProcessingItem) {
        manifest = manifest.copy(items = manifest.items.map { if (it.id == item.id) item else it })
        runCatching { store.saveProcessing(manifest) }
        onChange(manifest)
    }
}
