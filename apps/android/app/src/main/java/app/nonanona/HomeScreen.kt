package app.nonanona

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import app.nonanona.design.BottomBar
import app.nonanona.design.Button
import app.nonanona.design.ButtonVariant
import app.nonanona.design.DesignTypography
import app.nonanona.design.SectionBand
import app.nonanona.design.Spacing
import app.nonanona.design.StatusLabel
import app.nonanona.design.StatusRole
import app.nonanona.design.SummaryCard
import app.nonanona.design.TextRoles
import app.nonanona.design.readableWidth
import app.nonanona.feature.receiptimport.DraftRow
import app.nonanona.feature.receiptimport.DraftsEmpty
import app.nonanona.feature.receiptimport.createdAtText
import app.nonanona.feature.settlement.tripListItems
import app.nonanona.feature.trip.PendingInviteCard
import app.nonanona.feature.trip.RoomLoadFailure
import app.nonanona.feature.trip.TripSummary

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(
    state: AppUiState,
    snackbarHostState: SnackbarHostState?,
    /** 넓은 창에서 목록 옆에 열린 초안. 그 행을 고른 상태로 그린다. */
    selectedDraftId: String?,
    onPickPhotos: () -> Unit,
    onPickPdfs: () -> Unit,
    onOpenDraft: (String) -> Unit,
    onOpenInvite: () -> Unit,
    trips: List<TripSummary> = emptyList(),
    tripsFailure: RoomLoadFailure? = null,
    onOpenTrip: (TripSummary) -> Unit = {},
    onLogin: () -> Unit = {},
) {
    Scaffold(
        topBar = { TopAppBar(title = { Text(stringResource(R.string.app_name), style = DesignTypography.screenTitle) }) },
        bottomBar = {
            BottomBar(
                buttonText = stringResource(R.string.pick_photos),
                onClick = onPickPhotos,
                buttonModifier = Modifier.testTag("pick_photos"),
                leadingContent = {
                    Button(
                        text = stringResource(R.string.pick_pdfs),
                        onClick = onPickPdfs,
                        modifier = Modifier.fillMaxWidth().testTag("pick_pdfs"),
                        variant = ButtonVariant.Secondary,
                    )
                },
            )
        },
        snackbarHost = { snackbarHostState?.let { SnackbarHost(it) } },
    ) { padding ->
        LazyColumn(
            modifier =
                Modifier
                    .fillMaxSize()
                    .padding(padding)
                    .consumeWindowInsets(padding)
                    .readableWidth()
                    .testTag("home_screen"),
        ) {
            item {
                val session = state.session
                FlowRow(
                    itemVerticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(Spacing.s, Alignment.Start),
                    verticalArrangement = Arrangement.spacedBy(Spacing.xs),
                    modifier = Modifier.fillMaxWidth().padding(horizontal = Spacing.m, vertical = Spacing.s),
                ) {
                    StatusLabel(
                        text =
                            if (session == null) {
                                stringResource(R.string.account_signed_out)
                            } else {
                                stringResource(R.string.account_signed_in, session.displayName)
                            },
                        role = if (session == null) StatusRole.Neutral else StatusRole.Positive,
                        modifier = Modifier.testTag("account_status"),
                    )
                    // 초대 없이도 참여한 여행방을 보려면 로그인한다.
                    if (session == null) {
                        Button(
                            text = stringResource(R.string.home_login),
                            onClick = onLogin,
                            modifier = Modifier.testTag("home_login"),
                            variant = ButtonVariant.Text,
                        )
                    }
                }
            }
            val latest = state.drafts.firstOrNull()
            if (latest != null) {
                item {
                    val title = stringResource(R.string.drafts_section)
                    val saved = stringResource(R.string.status_local_only)
                    SummaryCard(
                        label = title,
                        amount = pluralStringResource(R.plurals.draft_photo_count, latest.photos.size, latest.photos.size),
                        detail = "$saved · ${latest.createdAtText()}",
                        artwork = R.drawable.friend_on_sky,
                        modifier =
                            Modifier.padding(Spacing.m).clearAndSetSemantics {
                                // 사진 수, 상태, 시각은 바로 아래의 초안 행에서 읽는다.
                                text = AnnotatedString(title)
                                heading()
                            },
                    )
                }
            } else {
                item {
                    Text(
                        stringResource(R.string.drafts_section),
                        style = TextRoles.sectionTitle,
                        modifier =
                            Modifier
                                .padding(start = Spacing.m, end = Spacing.m, top = Spacing.s, bottom = Spacing.xs)
                                .semantics { heading() },
                    )
                }
                if (state.loaded) {
                    item { DraftsEmpty(Modifier.padding(horizontal = Spacing.m).testTag("drafts_empty")) }
                }
            }
            items(state.drafts, key = { it.id }) { draft ->
                DraftRow(
                    draft,
                    selected = draft.id == selectedDraftId,
                    onClick = { onOpenDraft(draft.id) },
                    modifier = Modifier.testTag("draft_row"),
                )
            }
            if (state.pendingInvite != null || state.session != null) {
                item { SectionBand(Modifier.padding(vertical = Spacing.m)) }
                if (state.pendingInvite != null) {
                    item { PendingInviteCard(onOpen = onOpenInvite, modifier = Modifier.padding(horizontal = Spacing.m)) }
                }
                if (state.session != null) tripListItems(trips, tripsFailure, onOpenTrip)
            }
        }
    }
}
