package app.nonanona.feature.receiptimport

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import app.nonanona.design.DesignTypography
import app.nonanona.design.NavigateBackButton
import app.nonanona.design.Spacing
import app.nonanona.design.designColors
import app.nonanona.design.readableWidth

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
internal fun ReceiptEditorLayout(
    title: String,
    listTag: String,
    onBack: (() -> Unit)?,
    modifier: Modifier = Modifier,
    titleModifier: Modifier = Modifier,
    actions: (@Composable () -> Unit)? = null,
    snackbarHost: @Composable () -> Unit = {},
    content: LazyListScope.() -> Unit,
) {
    BoxWithConstraints(modifier.fillMaxSize()) {
        val largeText = LocalDensity.current.fontScale >= 1.5f
        val inlineActions = maxHeight < (if (largeText) 560.dp else 480.dp)
        val editing = WindowInsets.isImeVisible
        val colors = MaterialTheme.designColors
        Scaffold(
            modifier = Modifier.imePadding(),
            containerColor = colors.background,
            contentColor = colors.content,
            topBar = {
                // 낮은 창의 글자 자판은 앱 막대까지 두면 편집할 높이를 거의 남기지 않는다.
                if (!inlineActions || !editing) {
                    TopAppBar(
                        title = { Text(title, modifier = titleModifier, style = DesignTypography.screenTitle) },
                        navigationIcon = { onBack?.let { NavigateBackButton(it) } },
                        colors = TopAppBarDefaults.topAppBarColors(containerColor = colors.background, titleContentColor = colors.content),
                    )
                }
            },
            bottomBar = { if (!inlineActions && !editing) actions?.invoke() },
            snackbarHost = snackbarHost,
        ) { padding ->
            // 목록의 뷰포트 자체를 줄여, 자판이 뜨면 행 전체가 아닌 초점 입력칸을 위로 보낸다.
            LazyColumn(
                modifier =
                    Modifier
                        .fillMaxSize()
                        .padding(padding)
                        .consumeWindowInsets(padding)
                        .readableWidth()
                        .testTag(listTag),
            ) {
                content()
                if (inlineActions && actions != null) {
                    item(key = "editor-actions") { actions() }
                } else {
                    item(key = "editor-end") { Spacer(Modifier.height(Spacing.m)) }
                }
            }
        }
    }
}
