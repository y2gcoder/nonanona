package app.nonanona.design

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imeAnimationTarget
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDefaults
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.getSelectedDate
import androidx.compose.material3.minimumInteractiveComponentSize
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.nonanona.R
import kotlinx.coroutines.flow.collectLatest
import java.time.LocalDate
import java.time.YearMonth

/** 위 라벨, 입력 상자, 아래 오류 문장을 글자 입력과 선택기가 함께 쓴다. */
@Composable
internal fun InputFrame(
    label: String,
    errorMessage: String?,
    isActive: Boolean,
    keyboardFocused: Boolean,
    modifier: Modifier = Modifier,
    boxModifier: Modifier = Modifier,
    horizontalPadding: Dp = Spacing.m,
    hideLabel: Boolean = false,
    hideError: Boolean = false,
    content: @Composable () -> Unit,
) {
    val colors = MaterialTheme.designColors
    val edge = InputBorder.forState(colors, isActive, keyboardFocused, hasError = errorMessage != null)
    val shape = RoundedCornerShape(DesignTokens.Radius.radiusM)
    Column(modifier, verticalArrangement = Arrangement.spacedBy(Spacing.xs)) {
        Text(
            label,
            modifier = if (hideLabel) Modifier.semantics { hideFromAccessibility() } else Modifier,
            style = DesignTypography.supporting,
            color = colors.contentSecondary,
        )
        Box(
            modifier =
                Modifier
                    .fillMaxWidth()
                    .heightIn(min = DesignTokens.Size.inputHeight)
                    .clip(shape)
                    .background(colors.container)
                    .border(edge.width, edge.color, shape)
                    .then(boxModifier)
                    .padding(horizontal = horizontalPadding, vertical = Spacing.s),
            contentAlignment = Alignment.CenterStart,
        ) {
            content()
        }
        errorMessage?.let {
            Text(
                it,
                modifier = if (hideError) Modifier.semantics { hideFromAccessibility() } else Modifier,
                style = DesignTypography.supporting,
                color = colors.error,
            )
        }
    }
}

internal data class InputBorder(
    val color: Color,
    val width: Dp,
) {
    companion object {
        fun forState(
            colors: DesignTokens.Colors,
            isActive: Boolean,
            keyboardFocused: Boolean,
            hasError: Boolean,
        ): InputBorder {
            val color =
                when {
                    hasError -> colors.error
                    keyboardFocused -> colors.focus
                    isActive -> colors.ink
                    else -> Color.Transparent
                }
            return InputBorder(color, width = if (keyboardFocused) 2.dp else 1.dp)
        }
    }
}

enum class InputFieldKind { Text, Amount }

@Composable
fun InputField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    kind: InputFieldKind = InputFieldKind.Text,
    errorMessage: String? = null,
    keyboardType: KeyboardType = if (kind == InputFieldKind.Amount) KeyboardType.Decimal else KeyboardType.Text,
    autoCorrectEnabled: Boolean = false,
    revealWhileEditing: Boolean = false,
) {
    val colors = MaterialTheme.designColors
    var focused by remember { mutableStateOf(false) }
    val keyboardFocused = focused && LocalInputModeManager.current.inputMode == InputMode.Keyboard
    val amount = kind == InputFieldKind.Amount
    val boxModifier = if (revealWhileEditing) focusedInputBox(focused, value) else Modifier
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        modifier =
            modifier.fillMaxWidth().onFocusChanged { focused = it.isFocused }.semantics {
                errorMessage?.let { error(it) }
            },
        singleLine = true,
        textStyle =
            DesignTypography.rowTitle.copy(
                color = colors.content,
                textAlign = if (amount) TextAlign.End else TextAlign.Start,
                fontFeatureSettings = if (amount) "tnum" else null,
            ),
        keyboardOptions =
            KeyboardOptions(
                keyboardType = keyboardType,
                autoCorrectEnabled = autoCorrectEnabled,
            ),
        cursorBrush = SolidColor(colors.ink),
        decorationBox = { input ->
            // 라벨을 편집기의 장식 안에 둔다. contentDescription이 입력값을 가리는 것을 피하고 편집 동작을 보존한다.
            InputFrame(
                label,
                errorMessage,
                isActive = focused,
                keyboardFocused = keyboardFocused,
                boxModifier = boxModifier,
                hideError = true,
            ) {
                Box(Modifier.fillMaxWidth(), propagateMinConstraints = true) { input() }
            }
        },
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun focusedInputBox(
    focused: Boolean,
    value: String,
): Modifier {
    val requester = remember { BringIntoViewRequester() }
    val density = LocalDensity.current
    val ime = WindowInsets.ime
    val target = WindowInsets.imeAnimationTarget
    LaunchedEffect(focused, value, density, ime, target) {
        if (focused) {
            snapshotFlow {
                val end = target.getBottom(density)
                end > 0 && ime.getBottom(density) == end
            }.collectLatest { settled ->
                if (settled) {
                    // 기본 편집기는 커서를 드러낸다. 자판과 입력 뒤 배치가 정해지면 상자 전체를 드러낸다.
                    withFrameNanos {}
                    requester.bringIntoView()
                }
            }
        }
    }
    return Modifier.bringIntoViewRequester(requester)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DateInputField(
    label: String,
    date: LocalDate?,
    onDateChange: (LocalDate) -> Unit,
    modifier: Modifier = Modifier,
    errorMessage: String? = null,
    yearRange: IntRange = DatePickerDefaults.YearRange,
    buttonModifier: Modifier = Modifier,
) {
    var picking by rememberSaveable { mutableStateOf(false) }
    PickerInputFrame(
        label = label,
        value = date?.toString() ?: stringResource(R.string.design_choose_date),
        errorMessage = errorMessage,
        expanded = picking,
        onClick = { picking = true },
        modifier = modifier,
        buttonModifier = buttonModifier,
        icon = R.drawable.ic_design_calendar,
        tabularFigures = true,
    )
    if (picking) {
        val month = date?.let(YearMonth::from) ?: YearMonth.now()
        val state =
            rememberDatePickerState(
                initialSelectedDate = date?.takeIf { it.year in yearRange },
                initialDisplayedMonth = month.withYear(month.year.coerceIn(yearRange)),
                yearRange = yearRange,
            )
        DatePickerDialog(
            onDismissRequest = { picking = false },
            confirmButton = {
                TextButton(
                    onClick = {
                        state.getSelectedDate()?.let(onDateChange)
                        picking = false
                    },
                    enabled = state.selectedDateMillis != null,
                ) { Text(stringResource(R.string.design_picker_confirm)) }
            },
            dismissButton = {
                TextButton(onClick = { picking = false }) { Text(stringResource(R.string.design_picker_cancel)) }
            },
        ) {
            DatePicker(state, modifier = Modifier.verticalScroll(rememberScrollState()))
        }
    }
}

@Composable
fun CurrencyInputField(
    label: String,
    code: String,
    codes: List<String>,
    onCodeChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    errorMessage: String? = null,
    buttonModifier: Modifier = Modifier,
) {
    var expanded by remember { mutableStateOf(false) }
    PickerInputFrame(
        label = label,
        value = code.ifEmpty { stringResource(R.string.design_choose_currency) },
        errorMessage = errorMessage,
        expanded = expanded,
        onClick = { expanded = true },
        modifier = modifier,
        buttonModifier = buttonModifier,
        icon = R.drawable.ic_design_chevron,
        iconModifier = Modifier.rotate(90f),
        horizontalPadding = 12.dp,
    ) {
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            codes.forEach { option ->
                DropdownMenuItem(
                    text = { Text(option) },
                    onClick = {
                        expanded = false
                        onCodeChange(option)
                    },
                    modifier = Modifier.semantics { selected = option == code },
                )
            }
        }
    }
}

@Composable
private fun PickerInputFrame(
    label: String,
    value: String,
    errorMessage: String?,
    expanded: Boolean,
    onClick: () -> Unit,
    modifier: Modifier,
    buttonModifier: Modifier,
    icon: Int,
    iconModifier: Modifier = Modifier,
    horizontalPadding: Dp = Spacing.m,
    tabularFigures: Boolean = false,
    menu: @Composable () -> Unit = {},
) {
    val colors = MaterialTheme.designColors
    var focused by remember { mutableStateOf(false) }
    val keyboardFocused = focused && LocalInputModeManager.current.inputMode == InputMode.Keyboard
    InputFrame(
        label,
        errorMessage,
        isActive = expanded,
        keyboardFocused = keyboardFocused,
        modifier = modifier,
        boxModifier =
            buttonModifier
                .onFocusChanged { focused = it.isFocused }
                .clickable(role = Role.Button, onClick = onClick)
                .semantics { contentDescription = "$label, $value" },
        horizontalPadding = horizontalPadding,
        hideLabel = true,
    ) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(Spacing.s),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                value,
                modifier = Modifier.weight(1f),
                style = DesignTypography.rowTitle.copy(fontFeatureSettings = if (tabularFigures) "tnum" else null),
                color = colors.content,
            )
            Icon(
                painterResource(icon),
                contentDescription = null,
                modifier = iconModifier.size(20.dp),
                tint = colors.contentSecondary,
            )
        }
        menu()
    }
}

@Composable
fun PersonChip(
    name: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = MaterialTheme.designColors
    Surface(
        checked = selected,
        onCheckedChange = { onClick() },
        modifier = modifier.minimumInteractiveComponentSize().semantics { role = Role.Checkbox },
        shape = CircleShape,
        color = if (selected) colors.ink else colors.container,
        contentColor = if (selected) colors.onInk else colors.content,
    ) {
        Row(
            modifier = Modifier.heightIn(min = DesignTokens.Size.touchMin).padding(horizontal = Spacing.m, vertical = Spacing.s),
            horizontalArrangement = Arrangement.spacedBy(Spacing.xs),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (selected) {
                Icon(painterResource(R.drawable.ic_design_check), contentDescription = null, modifier = Modifier.size(14.dp))
            }
            Text(name, style = DesignTypography.chip)
        }
    }
}

@DesignPreview
@Composable
internal fun InputFieldPreview() {
    DesignPreviewFrame {
        var merchant by remember { mutableStateOf("さくら食堂") }
        var amount by remember { mutableStateOf("1,408") }
        var date by remember { mutableStateOf<LocalDate?>(LocalDate.of(2026, 11, 3)) }
        var currency by remember { mutableStateOf("JPY") }
        Column(verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
            InputField("가게", merchant, { merchant = it })
            InputField("금액", amount, { amount = it }, kind = InputFieldKind.Amount)
            DateInputField("날짜", date, { date = it })
            CurrencyInputField("통화", currency, listOf("JPY", "KRW", "USD"), { currency = it })
        }
    }
}

@DesignPreview
@Composable
internal fun PersonChipPreview() {
    DesignPreviewFrame {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(Spacing.s), verticalArrangement = Arrangement.spacedBy(Spacing.s)) {
            PersonChip("가나", selected = true, onClick = {})
            PersonChip("다라", selected = false, onClick = {})
            PersonChip("마바", selected = true, onClick = {})
        }
    }
}
