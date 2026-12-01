package app.nonanona.feature.trip

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.nonanona.R
import app.nonanona.design.BottomBar
import app.nonanona.design.Button
import app.nonanona.design.ButtonVariant
import app.nonanona.design.CategoryIcon
import app.nonanona.design.DesignTypography
import app.nonanona.design.ExpenseCategory
import app.nonanona.design.MemberLine
import app.nonanona.design.MemberLineEntry
import app.nonanona.design.NavigateBackButton
import app.nonanona.design.Spacing
import app.nonanona.design.StatusLabel
import app.nonanona.design.StatusRole
import app.nonanona.design.TextRoles
import app.nonanona.design.readableWidth

sealed interface JoinState {
    data object Idle : JoinState

    data object Joining : JoinState

    data class Failed(
        val failure: InviteAcceptFailure,
    ) : JoinState
}

@Composable
fun PendingInviteCard(
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier.fillMaxWidth().testTag("pending_invite_card"),
        horizontalArrangement = Arrangement.spacedBy(Spacing.m),
    ) {
        CategoryIcon(ExpenseCategory.Other)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Spacing.xs)) {
            Text(
                stringResource(R.string.invite_card_title),
                style = DesignTypography.rowTitle,
                modifier = Modifier.semantics { heading() },
            )
            Text(
                stringResource(R.string.invite_card_body),
                style = TextRoles.supporting,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            StatusLabel(stringResource(R.string.status_invite_pending), StatusRole.Attention)
            Button(
                text = stringResource(R.string.invite_card_action),
                onClick = onOpen,
                modifier = Modifier.testTag("pending_invite_open"),
                variant = ButtonVariant.Secondary,
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun InviteScreen(
    signedInName: String?,
    join: JoinState,
    snackbarHostState: SnackbarHostState?,
    onLogin: () -> Unit,
    onJoin: () -> Unit,
    /** 목록 옆에 보일 때(두 칸)는 null. */
    onBack: (() -> Unit)?,
    illustration: (@Composable () -> Unit)? = null,
) {
    val signedIn = signedInName != null
    val failure = (join as? JoinState.Failed)?.failure
    val terminalStatus =
        when (failure) {
            InviteAcceptFailure.InviteExpired -> R.string.status_invite_expired
            InviteAcceptFailure.InviteInvalid -> R.string.status_invite_invalid
            InviteAcceptFailure.RoomFinalized -> R.string.status_invite_room_finalized
            else -> null
        }
    Scaffold(
        topBar = {
            TopAppBar(title = { Text(stringResource(R.string.invite_title)) }, navigationIcon = { onBack?.let { NavigateBackButton(it) } })
        },
        bottomBar = {
            if (terminalStatus == null) {
                val (label, action) =
                    when {
                        !signedIn && failure == InviteAcceptFailure.SessionExpired -> R.string.invite_action_relogin to onLogin
                        !signedIn -> R.string.invite_action_login to onLogin
                        failure != null -> R.string.action_retry to onJoin
                        else -> R.string.invite_action_join to onJoin
                    }
                BottomBar(
                    buttonText = stringResource(label),
                    onClick = action,
                    guidance = signedInName?.let { stringResource(R.string.account_signed_in, it) },
                    enabled = join != JoinState.Joining,
                    buttonModifier = Modifier.testTag("invite_primary"),
                )
            }
        },
        snackbarHost = { snackbarHostState?.let { SnackbarHost(it) } },
    ) { padding ->
        BoxWithConstraints(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding)) {
            // 스크롤 안쪽 높이는 무한이므로 상단·하단 막대를 뺀 실제 본문 높이로 판단한다.
            val hasRoomForArtwork = maxWidth >= 320.dp && maxHeight >= 400.dp && LocalDensity.current.fontScale < 1.5f
            Column(
                modifier =
                    Modifier
                        .fillMaxSize()
                        .readableWidth()
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = Spacing.m, vertical = Spacing.l)
                        .testTag("invite_screen"),
                verticalArrangement = Arrangement.spacedBy(Spacing.m),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (illustration != null && hasRoomForArtwork) {
                    Box(Modifier.clearAndSetSemantics {}) { illustration() }
                }
                Text(
                    stringResource(R.string.invite_heading),
                    style = DesignTypography.heading,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.semantics { heading() },
                )
                Text(
                    stringResource(if (signedIn) R.string.invite_body_signed_in else R.string.invite_body_signed_out),
                    style = TextRoles.body,
                    textAlign = TextAlign.Center,
                )
                StatusLabel(
                    stringResource(terminalStatus ?: R.string.status_invite_pending),
                    if (terminalStatus == null) StatusRole.Attention else StatusRole.Error,
                    Modifier.testTag("invite_status"),
                )
                when (join) {
                    JoinState.Joining -> {
                        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.s), verticalAlignment = Alignment.CenterVertically) {
                            CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
                            Text(stringResource(R.string.invite_joining), style = TextRoles.supporting)
                        }
                    }

                    is JoinState.Failed -> {
                        Text(
                            stringResource(join.failure.messageRes()),
                            style = TextRoles.supporting,
                            color = MaterialTheme.colorScheme.error,
                            textAlign = TextAlign.Center,
                            modifier = Modifier.testTag("invite_failed"),
                        )
                    }

                    JoinState.Idle -> {}
                }
            }
        }
    }
}

private fun InviteAcceptFailure.messageRes(): Int =
    when (this) {
        InviteAcceptFailure.SessionExpired -> R.string.invite_failure_session_expired
        InviteAcceptFailure.InviteExpired -> R.string.invite_failure_expired
        InviteAcceptFailure.InviteInvalid -> R.string.invite_failure_invalid
        InviteAcceptFailure.RoomFinalized -> R.string.invite_failure_room_finalized
        InviteAcceptFailure.Network -> R.string.failure_network
        InviteAcceptFailure.Unavailable -> R.string.invite_failure_unavailable
        InviteAcceptFailure.Unknown -> R.string.invite_failed
    }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TripRoomScreen(
    room: TripRoom,
    localDraftCount: Int,
    snackbarHostState: SnackbarHostState?,
    /** 목록 옆에 보일 때(두 칸)는 null. */
    onBack: (() -> Unit)?,
) {
    Scaffold(
        topBar = {
            if (onBack != null) TopAppBar(title = {}, navigationIcon = { NavigateBackButton(onBack) })
        },
        snackbarHost = { snackbarHostState?.let { SnackbarHost(it) } },
    ) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(bottom = Spacing.l),
            modifier =
                Modifier
                    .fillMaxSize()
                    .padding(padding)
                    .consumeWindowInsets(padding)
                    .readableWidth()
                    .testTag("room_screen"),
        ) {
            item {
                Column(
                    Modifier.padding(horizontal = Spacing.m, vertical = Spacing.s),
                    verticalArrangement = Arrangement.spacedBy(Spacing.m),
                ) {
                    Text(room.name, style = DesignTypography.screenTitle, modifier = Modifier.semantics { heading() })
                    StatusLabel(stringResource(R.string.room_status_joined), StatusRole.Positive, Modifier.testTag("room_status"))
                    MemberLine(room.members.map { MemberLineEntry(it.displayName, it.isHost, it.isMe && !it.isHost) })
                }
            }
            if (localDraftCount > 0) {
                item {
                    Text(
                        pluralStringResource(R.plurals.room_drafts_note, localDraftCount, localDraftCount),
                        style = TextRoles.supporting,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = Spacing.m, vertical = Spacing.s),
                    )
                }
            }
        }
    }
}
