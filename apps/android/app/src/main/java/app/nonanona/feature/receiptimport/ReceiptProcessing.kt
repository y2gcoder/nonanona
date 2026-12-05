package app.nonanona.feature.receiptimport

import org.json.JSONArray
import org.json.JSONObject

/** 사진 한 장을 처리하지 못한 이유. 화면 문구는 앱이 이 값으로 정한다. */
enum class ProcessingFailure {
    /** 글자를 하나도 읽지 못했다(초점이 나간 사진 등). */
    Unreadable,
    MissingTotal,

    /** 이전 판이 남긴 실패(합계는 찾았지만 날짜가 없었다). 지금은 날짜를 비운 제안으로 검토 화면에 보내므로 만들지 않는다(#139). */
    MissingDate,
    InvalidImage,

    /** OCR 엔진 오류나 일시적 실패. 다시 시도할 수 있다. */
    RecognitionError,
}

class ProcessingException(
    val failure: ProcessingFailure,
) : Exception(failure.name)

/** 기기 밖으로 나갈 수 있는 값만 담은 영수증 필드. OCR 전문이나 원본 정보는 들어가지 않는다. */
data class AllowedReceiptFields(
    /** yyyy-MM-dd */
    val date: String,
    /** 통화의 최소 단위(엔은 1엔). */
    val amountMinor: Long,
    /** ISO 4217. 일본 영수증 기본값은 JPY다. */
    val currency: String,
    val merchant: String?,
) {
    fun toJson(): JSONObject =
        JSONObject()
            .put("date", date)
            .put("amountMinor", amountMinor)
            .put("currency", currency)
            .put("merchant", merchant)

    companion object {
        fun fromJson(o: JSONObject) =
            AllowedReceiptFields(
                date = o.getString("date"),
                amountMinor = o.getLong("amountMinor"),
                currency = o.getString("currency"),
                merchant = if (o.isNull("merchant")) null else o.optString("merchant"),
            )
    }
}

/**
 * OCR이 제안한 값. 확인한 값([AllowedReceiptFields])과 달리 날짜가 비어 있을 수 있다(#139). 합계를 찾았지만 사진에 날짜가 없으면
 * (결제일이 없는 결제 화면·메일 캡처) 날짜를 비운 채 검토 화면으로 보내고, 사용자가 날짜를 넣어야 확인된다. 저장 형식은
 * [AllowedReceiptFields]와 같고 날짜가 없으면 `date` 키가 빠진다. 날짜가 늘 있던 이전 제안 파일도 그대로 읽는다.
 */
data class ProposedFields(
    /** yyyy-MM-dd. 사진에서 날짜를 찾지 못했으면 null. */
    val date: String?,
    val amountMinor: Long,
    val currency: String,
    val merchant: String?,
) {
    /** 제안 그대로 확인할 수 있는 값. 날짜가 없으면 null이다. */
    fun allowed(): AllowedReceiptFields? = date?.let { AllowedReceiptFields(it, amountMinor, currency, merchant) }

    fun toJson(): JSONObject =
        JSONObject()
            .put("date", date)
            .put("amountMinor", amountMinor)
            .put("currency", currency)
            .put("merchant", merchant)

    companion object {
        fun fromJson(o: JSONObject) =
            ProposedFields(
                date = if (o.isNull("date")) null else o.getString("date"),
                amountMinor = o.getLong("amountMinor"),
                currency = o.getString("currency"),
                merchant = if (o.isNull("merchant")) null else o.optString("merchant"),
            )
    }
}

/**
 * 사용자가 확인한 영수증: 허용 필드와 가림을 구운 사본의 위치·해시. 원본과 OCR 전문은 들어가지 않는다.
 * 읽지 못한 사진에 값을 직접 입력해 확인하면 사본이 없다(artifactFileName == null). 이 경우 사진은 기기 밖으로 나가지 않는다.
 * [maskVerified]는 확인할 때 해시로 고정한 그 사본의 픽셀에서 칠할 가림을 확인했다는 표시다(#129). 이 표시 없이 저장된 이전 판
 * 확인분은 사본을 원본과 픽셀로 한 번 비교해, 같다고 확인되지 않으면 main과 같은 수준으로 받아들이고 [earlierAccepted]를 남긴다(ADR-0019).
 * 둘 다 없으면 기기 밖으로 나가지 않는다.
 */
data class ConfirmedReceipt(
    val itemId: String,
    val fields: AllowedReceiptFields,
    val artifactFileName: String?,
    val artifactSha256: String?,
    val maskVerified: Boolean = false,
    val earlierAccepted: Boolean = false,
) {
    /** 반출 경계의 가림 검사를 통과하는지. 해시·청크 검사는 경계가 따로 한다. */
    val mayLeaveDevice: Boolean get() = maskVerified || earlierAccepted

    val isManualEntry: Boolean get() = artifactFileName == null

    fun toJson(): JSONObject =
        JSONObject()
            .put("itemId", itemId)
            .put("fields", fields.toJson())
            .put("artifactFileName", artifactFileName)
            .put("artifactSha256", artifactSha256)
            .put("maskVerified", maskVerified)
            .put("earlierAccepted", earlierAccepted)

    companion object {
        fun fromJson(o: JSONObject) =
            ConfirmedReceipt(
                o.getString("itemId"),
                AllowedReceiptFields.fromJson(o.getJSONObject("fields")),
                if (o.isNull("artifactFileName")) null else o.getString("artifactFileName"),
                if (o.isNull("artifactSha256")) null else o.getString("artifactSha256"),
                o.optBoolean("maskVerified", false),
                o.optBoolean("earlierAccepted", false),
            )
    }
}

/** 기기 밖으로 보낼 수 있는 한 건: 확인한 영수증과, 경계 검사를 통과한 가림 사본 바이트·해시. */
class OutboundReceipt(
    val receipt: ConfirmedReceipt,
    val artifactPng: ByteArray,
    val artifactSha256: String,
)

/** 기기 밖으로 보낼 수 있는 직접 입력 한 건: 읽지 못한 사진에 사용자가 확인한 허용 필드뿐이다. 사진·사본은 담지 않는다. */
data class OutboundManualEntry(
    val itemId: String,
    val fields: AllowedReceiptFields,
)

enum class ItemState { Queued, Processing, Ready, Failed, Confirmed }

data class ProcessingItem(
    val id: String,
    val position: Int,
    val photoFileName: String,
    val state: ItemState,
    val attempts: Int = 0,
    val failure: ProcessingFailure? = null,
    val confirmed: ConfirmedReceipt? = null,
    /** 사본 픽셀이 원본과 같은 이전 판 확인분을 확인 전으로 되돌린 사진(#129). 다시 확인하면 지운다. */
    val needsReconfirm: Boolean = false,
) {
    fun toJson(): JSONObject =
        JSONObject()
            .put("id", id)
            .put("position", position)
            .put("photoFileName", photoFileName)
            .put("state", state.name)
            .put("attempts", attempts)
            .put("failure", failure?.name)
            .put("confirmed", confirmed?.toJson())
            .put("needsReconfirm", needsReconfirm)

    companion object {
        fun fromJson(o: JSONObject) =
            ProcessingItem(
                id = o.getString("id"),
                position = o.getInt("position"),
                photoFileName = o.getString("photoFileName"),
                state = ItemState.valueOf(o.getString("state")),
                attempts = o.getInt("attempts"),
                failure = if (o.isNull("failure")) null else ProcessingFailure.valueOf(o.getString("failure")),
                confirmed = o.optJSONObject("confirmed")?.let(ConfirmedReceipt::fromJson),
                needsReconfirm = o.optBoolean("needsReconfirm", false),
            )
    }
}

/** 초안 하나의 사진별 처리 상태. 모든 변화는 화면에 알리기 전에 디스크에 먼저 쓴다. */
data class ProcessingManifest(
    val draftId: String,
    val items: List<ProcessingItem>,
    /** 앱이 처리 도중 끝나 다시 대기열로 돌린 사진 수(누적). */
    val recoveredCount: Int = 0,
) {
    val processedCount: Int get() = items.count { it.state in setOf(ItemState.Ready, ItemState.Failed, ItemState.Confirmed) }

    /** 이전 판 확인분 중 가림이 사본에 적용되지 않았을 수 있어 다시 확인해야 하는 사진 수. */
    val reconfirmCount: Int get() = items.count { it.needsReconfirm }

    fun toJson(): String =
        JSONObject()
            .put("draftId", draftId)
            .put("recoveredCount", recoveredCount)
            .put("items", JSONArray(items.map { it.toJson() }))
            .toString()

    companion object {
        fun fromJson(text: String): ProcessingManifest {
            val o = JSONObject(text)
            val items = o.getJSONArray("items")
            return ProcessingManifest(
                draftId = o.getString("draftId"),
                items = (0 until items.length()).map { ProcessingItem.fromJson(items.getJSONObject(it)) },
                recoveredCount = o.getInt("recoveredCount"),
            )
        }
    }
}

/** 처리 속도를 늦추거나 첫 시도를 실패시키는 검증용 설정. 기본값은 꺼짐이며 debug 빌드에서만 넘긴다. */
data class ProcessingHooks(
    val delayMillisPerItem: Long = 0,
    val failFirstAttemptAtPosition: Int? = null,
    /** 이 위치 사진의 가림 제안을 비운다(제안이 민감한 줄을 놓친 경우를 재현). */
    val dropSuggestionsAtPosition: Int? = null,
    /** 이 위치 사진의 제안 날짜를 비운다(결제일이 없는 캡처를 재현, #139). */
    val dropDateAtPosition: Int? = null,
    /** 이 위치 사진을 확인할 때 가림을 칠하지 않고 굽는다(가림이 사본에 칠해지지 않은 경우를 재현). */
    val unpaintedMaskAtPosition: Int? = null,
)

enum class ProcessorError {
    ItemNotFound,
    WrongState,
    InvalidFields,

    /** 확인할 사본의 픽셀에 칠할 가림이 칠해지지 않았다. 사본을 쓰지 않고 확인 전으로 둔다. */
    MaskNotPainted,

    /** 저장한 품목 계획 파일이 있는데 풀 수 없거나 확인한 영수증(합계·통화)과 맞지 않는다. 파일은 그대로 둔다. */
    ItemPlanInvalid,
}

class ProcessorException(
    val error: ProcessorError,
) : Exception(error.name)

/** 기기 밖으로 내보내기 직전 검사에서 걸린 이유. 하나라도 걸리면 아무것도 내보내지 않는다. */
class BoundaryViolation(
    val reason: String,
) : Exception(reason)
