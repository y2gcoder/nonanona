package app.nonanona.feature.receiptimport

import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import app.nonanona.R
import app.nonanona.design.BottomBar
import app.nonanona.design.Button
import app.nonanona.design.ButtonVariant
import app.nonanona.design.CurrencyInputField
import app.nonanona.design.DateInputField
import app.nonanona.design.DesignTokens
import app.nonanona.design.DesignTypography
import app.nonanona.design.InfoRow
import app.nonanona.design.InputField
import app.nonanona.design.InputFieldKind
import app.nonanona.design.SectionBand
import app.nonanona.design.Spacing
import app.nonanona.design.StatusLabel
import app.nonanona.design.StatusRole
import app.nonanona.design.TextRoles
import app.nonanona.design.designColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.time.LocalDate

/** 검토 화면에서 사용자가 바꾼 것 하나. ViewModel이 저장된 입력(ReviewDraft)에 적용하고 바로 디스크에 쓴다(iOS와 같음). */
sealed interface ReviewEdit {
    data class Date(
        val text: String,
    ) : ReviewEdit

    data class Amount(
        val text: String,
    ) : ReviewEdit

    data class Currency(
        val code: String,
    ) : ReviewEdit

    data class Merchant(
        val text: String,
    ) : ReviewEdit

    data class ToggleLine(
        val id: Int,
    ) : ReviewEdit

    data object AddRegion : ReviewEdit

    data class MoveRegion(
        val id: String,
        val delta: Int,
    ) : ReviewEdit

    data class ResizeRegion(
        val id: String,
        val delta: Int,
    ) : ReviewEdit

    data class RemoveRegion(
        val id: String,
    ) : ReviewEdit
}

/** "확인하고 다음"이 확인하지 못한 이유. 어느 쪽이든 확인 전 상태와 입력은 그대로다. */
enum class ConfirmFailure {
    /** 확인 상태나 사본을 기기에 쓰지 못했다. */
    Storage,

    /** 확인할 사본에 가림이 칠해지지 않았다. 그 사진은 올리지 않는다. */
    MaskNotPainted,
}

/** 검토 화면이 그리는 값. 화면은 이 값과 동작만 알고, 저장·굽기는 ViewModel과 처리기가 맡는다. */
class ReceiptReviewContent(
    val item: ProcessingItem,
    val photo: File,
    /** 기기 안에서만 쓰는 OCR 제안(읽은 줄 전체 포함). 읽지 못했거나 아직 읽는 중이면 null. */
    val proposal: OcrProposal?,
    val review: ResolvedReview,
    val problems: Set<FieldProblem>,
    val preview: MaskPreview?,
    val confirmedArtifact: ByteArray?,
    val confirmedCount: Int,
    val totalCount: Int,
    val busy: Boolean,
    val showsMaskedPreview: Boolean,
    /** 고친 입력을 디스크에 쓰지 못했다(입력은 화면·메모리에 남아 있다). */
    val saveFailed: Boolean = false,
    /** 확인을 디스크에 남기지 못했다(확인되지 않았다). */
    val confirmFailure: ConfirmFailure? = null,
)

class ReceiptReviewActions(
    val edit: (ReviewEdit) -> Unit,
    val requestPreview: () -> Unit,
    val retry: () -> Unit,
    val retrySave: () -> Unit,
    val confirmAndNext: () -> Unit,
    val setShowsMaskedPreview: (Boolean) -> Unit,
)

/**
 * 영수증 한 장의 검토: 기기 안 원본과 가린 사본을 비교하고, 가림(OCR 줄·직접 더한 띠)과 읽은 값을 고친 뒤
 * "확인하고 다음"으로 확인한다. 읽지 못한 사진은 이 사진만 다시 읽거나 값을 직접 입력한다.
 * 한 열로만 쌓는다(넓은 창에서는 영수증 목록 옆 칸이고, 두 칸은 접힘 양쪽에 놓인다).
 */
@Composable
fun ReceiptReviewScreen(
    content: ReceiptReviewContent,
    actions: ReceiptReviewActions,
    snackbarHostState: SnackbarHostState?,
    /** 목록 옆에 보일 때(두 칸)는 null: 뒤로 가기 화살표를 두지 않는다. 시스템 뒤로 가기는 그대로다. */
    onBack: (() -> Unit)?,
) {
    val item = content.item
    val reviewable = item.state == ItemState.Ready || item.state == ItemState.Failed
    ReceiptEditorLayout(
        title = stringResource(R.string.draft_photo_title, item.position),
        listTag = "review_screen",
        titleModifier = Modifier.testTag("review_title"),
        onBack = onBack,
        actions =
            if (reviewable) {
                { ConfirmBar(content, actions) }
            } else {
                null
            },
        snackbarHost = { snackbarHostState?.let { SnackbarHost(it) } },
    ) {
        item { Header(item, content) }
        item { ImageArea(content, actions) }
        when (item.state) {
            ItemState.Ready -> {
                item { MaskHeader(content, actions) }
                itemsIndexed(content.review.regions, key = { _, region -> "region-${region.id}" }) { index, region ->
                    RegionRow(index + 1, region, actions.edit)
                }
                items(
                    content.proposal
                        ?.ocr
                        ?.lines
                        .orEmpty(),
                    key = { "line-${it.id}" },
                ) { line ->
                    MaskLineRow(
                        line = line,
                        masked = line.id in content.review.maskLineIds,
                        suggested = line.id in content.proposal?.suggestedMaskLineIds.orEmpty(),
                        onToggle = { actions.edit(ReviewEdit.ToggleLine(line.id)) },
                    )
                }
                item { SectionBand() }
                item { Fields(content, actions, editable = true) }
            }

            ItemState.Failed -> {
                item { SectionBand() }
                item { FailedSection(item, actions) }
                item { Fields(content, actions, editable = true) }
            }

            ItemState.Confirmed -> {
                item { SectionBand() }
                item { Fields(content, actions, editable = false) }
            }

            ItemState.Queued, ItemState.Processing -> {}
        }
    }
}

@Composable
private fun Header(
    item: ProcessingItem,
    content: ReceiptReviewContent,
) {
    Column(Modifier.padding(horizontal = Spacing.m, vertical = Spacing.s), verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(Spacing.s),
            verticalArrangement = Arrangement.spacedBy(Spacing.xs),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            StatusLabel(stringResource(item.reviewStatusRes()), item.reviewStatusRole(), Modifier.testTag("review_status"))
            Text(
                stringResource(R.string.review_summary, content.confirmedCount, content.totalCount),
                style = TextRoles.supporting,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.testTag("review_progress"),
            )
        }
        Text(item.guidance(), style = TextRoles.supporting)
        // 사본이 원본과 같아 되돌린 이전 판 확인분(#129): 전에 고른 가림이 남지 않았으니 다시 고르게 알린다.
        if (item.state == ItemState.Ready && item.needsReconfirm) {
            Surface(color = MaterialTheme.colorScheme.errorContainer, shape = MaterialTheme.shapes.medium) {
                Text(
                    stringResource(R.string.review_mask_reconfirm),
                    style = TextRoles.supporting,
                    color = MaterialTheme.colorScheme.onErrorContainer,
                    modifier = Modifier.padding(Spacing.m).testTag("mask_reconfirm_notice"),
                )
            }
        }
        // 자동 가림이 불확실한 사진(MaskCheck): 안내 한 줄. 확인을 막지 않고, 가린 사본 미리보기는 펼쳐 연다(AppViewModel).
        if (item.state == ItemState.Ready && content.proposal?.maskCheck?.needsReview == true) {
            Surface(color = MaterialTheme.colorScheme.errorContainer, shape = MaterialTheme.shapes.medium) {
                Text(
                    stringResource(R.string.review_mask_doubt),
                    style = TextRoles.supporting,
                    color = MaterialTheme.colorScheme.onErrorContainer,
                    modifier = Modifier.padding(Spacing.m).testTag("mask_doubt_notice"),
                )
            }
        }
    }
}

@Composable
private fun ImageArea(
    content: ReceiptReviewContent,
    actions: ReceiptReviewActions,
) {
    val item = content.item
    val colors = MaterialTheme.designColors
    val segmentColors =
        SegmentedButtonDefaults.colors(
            activeContainerColor = colors.ink,
            activeContentColor = colors.onInk,
            activeBorderColor = colors.ink,
            inactiveContainerColor = colors.background,
            inactiveContentColor = colors.content,
            inactiveBorderColor = colors.line,
        )
    Column(Modifier.padding(horizontal = Spacing.m), verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
        if (item.state == ItemState.Ready) {
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().testTag("review_view_mode")) {
                SegmentedButton(
                    selected = !content.showsMaskedPreview,
                    onClick = { actions.setShowsMaskedPreview(false) },
                    colors = segmentColors,
                    shape = SegmentedButtonDefaults.itemShape(0, 2),
                    modifier = Modifier.testTag("review_view_original"),
                ) { Text(stringResource(R.string.review_view_original), style = DesignTypography.chip) }
                SegmentedButton(
                    selected = content.showsMaskedPreview,
                    onClick = { actions.setShowsMaskedPreview(true) },
                    colors = segmentColors,
                    shape = SegmentedButtonDefaults.itemShape(1, 2),
                    modifier = Modifier.testTag("review_view_masked"),
                ) { Text(stringResource(R.string.review_view_masked), style = DesignTypography.chip) }
            }
        }
        when {
            item.state == ItemState.Confirmed -> {
                val artifact = content.confirmedArtifact
                if (artifact != null) {
                    ReceiptImageFrame {
                        PngImage(
                            artifact,
                            stringResource(R.string.review_confirmed_description),
                            Modifier.testTag("review_confirmed_artifact"),
                        )
                    }
                } else {
                    Text(
                        stringResource(R.string.review_manual_note),
                        style = TextRoles.supporting,
                        modifier = Modifier.testTag("review_manual_note"),
                    )
                }
            }

            content.showsMaskedPreview && item.state == ItemState.Ready -> {
                MaskedPreview(content, actions)
            }

            else -> {
                val description =
                    if (item.state == ItemState.Ready) {
                        stringResource(R.string.review_original_masked_description, item.position, content.review.maskCount)
                    } else {
                        stringResource(R.string.review_original_description, item.position)
                    }
                ReceiptImageFrame {
                    OriginalPhoto(content.photo, content.proposal, if (item.state == ItemState.Ready) content.review else null, description)
                }
            }
        }
        if (item.state == ItemState.Ready) {
            Text(stringResource(R.string.review_device_only), style = TextRoles.caption, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun MaskedPreview(
    content: ReceiptReviewContent,
    actions: ReceiptReviewActions,
) {
    val preview = content.preview
    LaunchedEffect(preview == null) { if (preview == null) actions.requestPreview() }
    ReceiptImageFrame {
        // 가림을 고쳐 사본을 다시 그리는 동안에도 조작 위치가 움직이지 않게 사진 자리를 유지한다.
        Box(
            Modifier.fillMaxWidth().aspectRatio(content.proposal?.ocr.imageAspect()),
            contentAlignment = Alignment.Center,
        ) {
            if (preview != null) {
                PngImage(
                    preview.pngBytes,
                    stringResource(R.string.review_preview_description, preview.maskCount),
                    Modifier.testTag("review_preview"),
                )
            } else {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(Spacing.s),
                    modifier = Modifier.padding(Spacing.s),
                ) {
                    CircularProgressIndicator()
                    Text(stringResource(R.string.review_preview_loading))
                }
            }
        }
    }
}

private fun OcrResult?.imageAspect(): Float =
    if (this != null && pixelWidth > 0 && pixelHeight > 0) pixelWidth.toFloat() / pixelHeight else 0.75f

@Composable
private fun ReceiptImageFrame(content: @Composable () -> Unit) {
    Surface(
        color = MaterialTheme.designColors.container,
        shape = RoundedCornerShape(DesignTokens.Radius.radiusXl),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Box(Modifier.padding(Spacing.s)) { content() }
    }
}

@Composable
private fun MaskHeader(
    content: ReceiptReviewContent,
    actions: ReceiptReviewActions,
) {
    Column(Modifier.padding(horizontal = Spacing.m, vertical = Spacing.s), verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                stringResource(R.string.review_mask_count, content.review.maskCount),
                style = DesignTypography.bodyStrong,
                modifier = Modifier.semantics { heading() }.testTag("mask_count"),
            )
            Button(
                stringResource(R.string.review_add_region),
                onClick = { actions.edit(ReviewEdit.AddRegion) },
                modifier = Modifier.testTag("mask_add_region"),
                variant = ButtonVariant.Text,
            )
        }
        Text(
            stringResource(R.string.review_mask_warning),
            style = DesignTypography.supporting,
            color = MaterialTheme.designColors.contentSecondary,
            modifier = Modifier.testTag("mask_warning"),
        )
    }
}

/** OCR 한 줄의 가림 켜기·끄기. 줄 전체가 스위치 하나다(글자 크기를 따라 커진다). */
@Composable
private fun MaskLineRow(
    line: OcrLine,
    masked: Boolean,
    suggested: Boolean,
    onToggle: () -> Unit,
) {
    val on = stringResource(R.string.review_mask_line_on)
    val off = stringResource(R.string.review_mask_line_off)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.m),
        modifier =
            Modifier
                .fillMaxWidth()
                .heightIn(min = 48.dp)
                .toggleable(value = masked, role = Role.Switch, onValueChange = { onToggle() })
                .semantics { stateDescription = if (masked) on else off }
                .padding(horizontal = Spacing.m, vertical = Spacing.xs)
                .testTag("mask_line_${line.id}"),
    ) {
        Column(Modifier.weight(1f)) {
            Text(line.text, style = TextRoles.body)
            if (suggested) {
                Text(
                    stringResource(R.string.review_mask_suggested),
                    style = TextRoles.caption,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        Switch(checked = masked, onCheckedChange = null)
    }
}

/** 직접 더한 가림 띠 한 개. 끌기 대신 버튼과 TalkBack 동작(위로·아래로)으로 옮기고 크기를 바꾼다. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RegionRow(
    number: Int,
    region: MaskRegion,
    edit: (ReviewEdit) -> Unit,
) {
    val up = stringResource(R.string.review_region_up)
    val down = stringResource(R.string.review_region_down)
    val label = stringResource(R.string.review_region_label, number)
    val state = stringResource(R.string.review_region_state, region.topPercent, region.bottomPercent)
    Column(Modifier.padding(horizontal = Spacing.m, vertical = Spacing.xs), verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
        Text(
            stringResource(R.string.review_region, number, region.topPercent, region.bottomPercent),
            style = TextRoles.body,
            modifier =
                Modifier
                    .semantics {
                        contentDescription = label
                        stateDescription = state
                        customActions =
                            listOf(
                                CustomAccessibilityAction(up) {
                                    edit(ReviewEdit.MoveRegion(region.id, -MaskRegion.MOVE_STEP))
                                    true
                                },
                                CustomAccessibilityAction(down) {
                                    edit(ReviewEdit.MoveRegion(region.id, MaskRegion.MOVE_STEP))
                                    true
                                },
                            )
                    }.testTag("region_${number}_value"),
        )
        FlowRow(horizontalArrangement = Arrangement.spacedBy(Spacing.s), verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
            RegionButton(number, "up", R.string.review_region_up) { edit(ReviewEdit.MoveRegion(region.id, -MaskRegion.MOVE_STEP)) }
            RegionButton(number, "down", R.string.review_region_down) { edit(ReviewEdit.MoveRegion(region.id, MaskRegion.MOVE_STEP)) }
            RegionButton(number, "grow", R.string.review_region_grow) { edit(ReviewEdit.ResizeRegion(region.id, MaskRegion.RESIZE_STEP)) }
            RegionButton(
                number,
                "shrink",
                R.string.review_region_shrink,
            ) { edit(ReviewEdit.ResizeRegion(region.id, -MaskRegion.RESIZE_STEP)) }
            RegionButton(number, "remove", R.string.review_region_remove) { edit(ReviewEdit.RemoveRegion(region.id)) }
        }
    }
}

@Composable
private fun RegionButton(
    number: Int,
    tag: String,
    label: Int,
    onClick: () -> Unit,
) {
    val text = stringResource(label)
    val description = stringResource(R.string.review_region_action, number, text)
    Button(
        text,
        onClick,
        modifier = Modifier.semantics { contentDescription = description }.testTag("region_${number}_$tag"),
        variant = ButtonVariant.Secondary,
    )
}

@Composable
private fun FailedSection(
    item: ProcessingItem,
    actions: ReceiptReviewActions,
) {
    Column(Modifier.padding(horizontal = Spacing.m, vertical = Spacing.s), verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
        Text(stringResource(R.string.review_failed_title), style = TextRoles.sectionTitle, modifier = Modifier.semantics { heading() })
        Text(stringResource(item.reviewFailureRes()), style = TextRoles.body)
        Button(
            stringResource(R.string.review_retry),
            actions.retry,
            Modifier.testTag("review_retry"),
            variant = ButtonVariant.Secondary,
        )
        Text(stringResource(R.string.review_failed_help), style = TextRoles.supporting, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun Fields(
    content: ReceiptReviewContent,
    actions: ReceiptReviewActions,
    editable: Boolean,
) {
    val item = content.item
    Column(Modifier.padding(horizontal = Spacing.m, vertical = Spacing.s), verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
        Text(
            stringResource(if (editable && item.state == ItemState.Failed) R.string.review_manual_title else R.string.review_fields_title),
            style = TextRoles.sectionTitle,
            modifier = Modifier.semantics { heading() },
        )
        if (!editable) {
            val fields = item.confirmed?.fields ?: return@Column
            InfoRow(stringResource(R.string.review_merchant), fields.merchant ?: stringResource(R.string.review_merchant_none))
            InfoRow(stringResource(R.string.review_date), fields.date)
            InfoRow(
                stringResource(R.string.review_amount),
                "${ReviewForm.amountText(fields.amountMinor, fields.currency)} ${fields.currency}",
                modifier = Modifier.testTag("review_confirmed_amount"),
                isAmount = true,
                showDivider = false,
            )
            return@Column
        }
        InputField(
            label = stringResource(R.string.review_merchant),
            value = content.review.merchant,
            onValueChange = { actions.edit(ReviewEdit.Merchant(it)) },
            modifier = Modifier.testTag("review_merchant"),
            errorMessage = problem(content, FieldProblem.Merchant),
            revealWhileEditing = true,
        )
        DateInputField(
            label = stringResource(R.string.review_date),
            date = ReviewForm.validDate(content.review.date)?.let(LocalDate::parse),
            onDateChange = { actions.edit(ReviewEdit.Date(it.toString())) },
            modifier = Modifier.testTag("review_date_field"),
            errorMessage = problem(content, FieldProblem.Date),
            yearRange = ReviewForm.dateYears,
            buttonModifier = Modifier.testTag("review_date"),
        )
        val blankDate = content.proposal?.let { it.fields.date == null } == true && content.review.date.isBlank()
        if (item.state == ItemState.Ready && blankDate) {
            Text(
                stringResource(R.string.review_date_missing),
                style = TextRoles.caption,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.testTag("review_date_missing"),
            )
        }
        BoxWithConstraints {
            val stack = maxWidth < 300.dp || LocalDensity.current.fontScale >= 1.5f
            if (stack) {
                Column(verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
                    ReviewAmount(content, actions)
                    ReviewCurrency(content, actions)
                }
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy(Spacing.s)) {
                    ReviewAmount(content, actions, Modifier.weight(1f))
                    ReviewCurrency(content, actions, Modifier.weight(1f))
                }
            }
        }
        if (content.proposal?.needsTotalReview == true) {
            Text(
                stringResource(R.string.review_total_check),
                style = TextRoles.caption,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Text(stringResource(R.string.review_currency_note), style = TextRoles.caption, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun ReviewAmount(
    content: ReceiptReviewContent,
    actions: ReceiptReviewActions,
    modifier: Modifier = Modifier,
) {
    InputField(
        label = stringResource(R.string.review_amount),
        value = content.review.amount,
        onValueChange = { actions.edit(ReviewEdit.Amount(it)) },
        modifier = modifier.testTag("review_amount"),
        kind = InputFieldKind.Amount,
        errorMessage = problem(content, FieldProblem.Amount),
        revealWhileEditing = true,
    )
}

@Composable
private fun ReviewCurrency(
    content: ReceiptReviewContent,
    actions: ReceiptReviewActions,
    modifier: Modifier = Modifier,
) {
    CurrencyInputField(
        label = stringResource(R.string.review_currency),
        code = content.review.currency,
        codes = ReviewForm.currencies.map { it.first },
        onCodeChange = { actions.edit(ReviewEdit.Currency(it)) },
        modifier = modifier,
        errorMessage = problem(content, FieldProblem.Currency),
        buttonModifier = Modifier.testTag("review_currency"),
    )
}

@Composable
private fun problem(
    content: ReceiptReviewContent,
    field: FieldProblem,
): String? {
    if (field !in content.problems) return null
    return stringResource(
        when (field) {
            FieldProblem.Date -> R.string.review_problem_date
            FieldProblem.Amount -> R.string.review_problem_amount
            FieldProblem.Currency -> R.string.review_problem_currency
            FieldProblem.Merchant -> R.string.review_problem_merchant
        },
    )
}

@Composable
private fun ConfirmBar(
    content: ReceiptReviewContent,
    actions: ReceiptReviewActions,
) {
    val colors = MaterialTheme.designColors
    val hasProblems = content.problems.isNotEmpty()
    val hint =
        when {
            content.problems == setOf(FieldProblem.Date) && content.review.date.isBlank() -> R.string.review_hint_date_missing
            hasProblems -> R.string.review_hint_problems
            content.item.state == ItemState.Failed -> R.string.review_hint_manual
            else -> R.string.review_hint_ready
        }
    // 누를 수 없을 때 TalkBack이 버튼에서 바로 이유를 읽는다(막대의 안내 문장과 같은 글).
    val blocked = if (hasProblems) stringResource(hint) else null
    BottomBar(
        stringResource(R.string.review_confirm_next),
        actions.confirmAndNext,
        enabled = !hasProblems && !content.busy,
        buttonModifier =
            Modifier.testTag("review_confirm_next").semantics {
                if (blocked != null) stateDescription = blocked
            },
    ) {
        if (content.confirmFailure != null) {
            Text(
                stringResource(
                    when (content.confirmFailure) {
                        ConfirmFailure.Storage -> R.string.review_confirm_error
                        ConfirmFailure.MaskNotPainted -> R.string.review_confirm_mask_error
                    },
                ),
                style = DesignTypography.supporting,
                color = colors.error,
                modifier = Modifier.testTag("review_confirm_error"),
            )
        }
        if (content.saveFailed) {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(Spacing.s, Alignment.End),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    stringResource(R.string.review_save_error),
                    style = DesignTypography.supporting,
                    color = colors.error,
                    modifier = Modifier.testTag("review_save_error"),
                )
                Button(
                    stringResource(R.string.review_save_retry),
                    actions.retrySave,
                    Modifier.testTag("review_save_retry"),
                    variant = ButtonVariant.Text,
                )
            }
        }
        Text(
            stringResource(hint),
            style = DesignTypography.supporting,
            color = if (hasProblems) colors.error else colors.contentSecondary,
            modifier = Modifier.testTag("review_confirm_hint"),
        )
    }
}

@Composable
private fun PngImage(
    bytes: ByteArray,
    description: String,
    modifier: Modifier = Modifier,
) {
    val bitmap by produceState<ImageBitmap?>(null, bytes) {
        value = withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap() }
    }
    val image = bitmap
    // 사본 그림 하나만 읽힌다(가린 곳의 글자는 그림에 없고, 설명에도 넣지 않는다).
    Box(modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = description }) {
        if (image != null) {
            Image(image, contentDescription = null, contentScale = ContentScale.FillWidth, modifier = Modifier.fillMaxWidth())
        }
    }
}

/** 기기 안 원본. 확인 전에는 가릴 곳(고른 줄·더한 띠)을 반투명 검은 띠로 겹쳐 보여 준다(사본은 확인 때 따로 굽는다). */
@Composable
private fun OriginalPhoto(
    file: File,
    proposal: OcrProposal?,
    masked: ResolvedReview?,
    description: String,
) {
    val bitmap by produceState<ImageBitmap?>(null, file) { value = withContext(Dispatchers.IO) { decodeSampled(file, 1600) } }
    val image = bitmap
    val aspect = image?.let { it.width.toFloat() / it.height } ?: proposal?.ocr.imageAspect()
    val shapes = overlayShapes(proposal, masked)
    Box(
        Modifier
            .fillMaxWidth()
            .aspectRatio(aspect)
            .background(MaterialTheme.designColors.container)
            // testTag는 clearAndSetSemantics보다 앞에 둔다(뒤에 두면 함께 지워진다).
            .testTag("review_original")
            .clearAndSetSemantics { contentDescription = description },
    ) {
        if (image !=
            null
        ) {
            Image(image, contentDescription = null, contentScale = ContentScale.FillBounds, modifier = Modifier.fillMaxSize())
        }
        // 겹친 가림(같은 행의 라벨·번호 조각)도 한 번만 칠한다: 레이어 전체를 반투명으로 두고 안에는 불투명하게 그린다.
        Canvas(
            Modifier.fillMaxSize().graphicsLayer {
                alpha = 0.55f
                compositingStrategy = CompositingStrategy.Offscreen
            },
        ) {
            val shade = Color.Black
            // 칠하는 순서대로: 보존 상자 되돌림은 앞서 칠한 검정을 지운다(Offscreen 레이어 안이라 사진은 지워지지 않는다).
            shapes.forEach { (xs, ys, restore) ->
                val blend = if (restore) BlendMode.Clear else DrawScope.DefaultBlendMode
                if (xs.size == 2) {
                    // 사각형: xs = [l, r], ys = [t, b]
                    drawRect(
                        shade,
                        Offset((xs[0] * size.width).toFloat(), (ys[0] * size.height).toFloat()),
                        Size(((xs[1] - xs[0]) * size.width).toFloat(), ((ys[1] - ys[0]) * size.height).toFloat().coerceAtLeast(2f)),
                        blendMode = blend,
                    )
                } else {
                    val path = Path()
                    path.moveTo((xs[0] * size.width).toFloat(), (ys[0] * size.height).toFloat())
                    for (i in 1 until xs.size) path.lineTo((xs[i] * size.width).toFloat(), (ys[i] * size.height).toFloat())
                    path.close()
                    drawPath(path, shade, blendMode = blend)
                }
            }
        }
    }
}

/** 원본 위 겹침 도형 하나(0~1 좌표). 사각형은 ([l, r], [t, b]), 기울어진 띠는 네 점. [restore]면 앞서 칠한 검정을 지운다. */
internal data class OverlayShape(
    val xs: List<Double>,
    val ys: List<Double>,
    val restore: Boolean = false,
)

/** 그 점(0~1)이 겹침에서 검정인지. 칠하는 순서대로 마지막에 그 점을 담은 도형이 정한다(굽은 사본과 같다). */
internal fun List<OverlayShape>.covers(
    nx: Double,
    ny: Double,
): Boolean = lastOrNull { it.contains(nx, ny) }?.restore == false

private fun OverlayShape.contains(
    nx: Double,
    ny: Double,
): Boolean {
    if (xs.size == 2) return nx >= xs[0] && nx < xs[1] && ny >= ys[0] && ny < ys[1]
    var inside = false
    var j = xs.size - 1
    for (i in xs.indices) {
        if ((ys[i] > ny) != (ys[j] > ny) && nx < (xs[j] - xs[i]) * (ny - ys[i]) / (ys[j] - ys[i]) + xs[i]) inside = !inside
        j = i
    }
    return inside
}

/**
 * 확인 때 굽는 가림과 같은 도형(Masking.shapes·regionRects, 칠하는 순서 그대로)을 0~1 좌표로. 보존 상자 되돌림도 넣어,
 * 사본에서 원본으로 돌아오는 곳을 가린 것처럼 보이지 않게 한다.
 */
internal fun overlayShapes(
    proposal: OcrProposal?,
    masked: ResolvedReview?,
): List<OverlayShape> {
    if (masked == null) return emptyList()
    val width = proposal?.ocr?.pixelWidth?.coerceAtLeast(1) ?: 1
    val height = proposal?.ocr?.pixelHeight?.coerceAtLeast(1) ?: 1
    val lines = proposal?.ocr?.lines.orEmpty()
    val suggested = proposal?.suggestedMaskLineIds.orEmpty().toSet()
    val regionShapes = masked.regions.map { OverlayShape(listOf(0.0, 1.0), listOf(it.topPercent / 100.0, it.bottomPercent / 100.0)) }

    fun of(
        shape: MaskShape,
        restore: Boolean,
    ): OverlayShape =
        when (shape) {
            is MaskShape.Rect -> {
                OverlayShape(
                    listOf(shape.left.toDouble() / width, shape.right.toDouble() / width),
                    listOf(shape.top.toDouble() / height, shape.bottom.toDouble() / height),
                    restore,
                )
            }

            is MaskShape.Quad -> {
                OverlayShape(shape.xs.map { it / width }, shape.ys.map { it / height }, restore)
            }

            is MaskShape.Restore -> {
                of(shape.area, restore = true)
            }
        }
    return Masking.shapes(lines, masked.maskLineIds, suggested, width, height).map { of(it, restore = false) } + regionShapes
}

/** 화면용으로 줄여 읽되 OCR·굽기와 같은 디코딩(EXIF 방향 적용)을 쓴다. 읽지 못하면 null(빈 칸). */
internal fun decodeSampled(
    file: File,
    maxPx: Int,
): ImageBitmap? = runCatching { ReceiptImages.decode(file, maxPx).asImageBitmap() }.getOrNull()

internal fun ProcessingItem.reviewStatusRes(): Int =
    when (state) {
        ItemState.Queued -> R.string.processing_queued
        ItemState.Processing -> R.string.processing_running
        ItemState.Ready -> R.string.processing_ready
        ItemState.Failed -> R.string.processing_failed
        ItemState.Confirmed -> if (confirmed?.isManualEntry == true) R.string.review_status_manual else R.string.processing_confirmed
    }

internal fun ProcessingItem.reviewStatusRole(): StatusRole =
    when (state) {
        ItemState.Queued, ItemState.Processing -> StatusRole.Neutral
        ItemState.Ready -> StatusRole.Attention
        ItemState.Failed -> StatusRole.Error
        ItemState.Confirmed -> StatusRole.Positive
    }

@Composable
private fun ProcessingItem.guidance(): String =
    when (state) {
        ItemState.Queued -> {
            stringResource(R.string.review_guidance_queued)
        }

        ItemState.Processing -> {
            stringResource(if (attempts > 1) R.string.review_guidance_retrying else R.string.review_guidance_processing, position)
        }

        ItemState.Ready -> {
            stringResource(R.string.review_guidance_ready)
        }

        ItemState.Failed -> {
            stringResource(R.string.review_guidance_failed)
        }

        ItemState.Confirmed -> {
            stringResource(R.string.review_guidance_confirmed)
        }
    }

private fun ProcessingItem.reviewFailureRes(): Int =
    when (failure) {
        ProcessingFailure.Unreadable -> R.string.review_failure_unreadable
        ProcessingFailure.MissingTotal -> R.string.processing_failure_missing_total
        ProcessingFailure.MissingDate -> R.string.processing_failure_missing_date
        ProcessingFailure.InvalidImage -> R.string.processing_failure_invalid_image
        ProcessingFailure.RecognitionError, null -> R.string.processing_failure_recognition
    }
