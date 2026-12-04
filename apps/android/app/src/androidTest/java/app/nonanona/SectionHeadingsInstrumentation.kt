package app.nonanona

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import app.nonanona.design.NonanonaTheme
import app.nonanona.feature.account.AccountId
import app.nonanona.feature.account.AccountSession
import app.nonanona.feature.settlement.FinalSettlement
import app.nonanona.feature.settlement.LedgerMember
import app.nonanona.feature.settlement.MemberId
import app.nonanona.feature.settlement.RoomLedger
import app.nonanona.feature.settlement.RoomLedgerScreen
import app.nonanona.feature.settlement.SettlementPreview
import app.nonanona.feature.settlement.SettlementScreen
import app.nonanona.feature.settlement.Transfer
import app.nonanona.feature.trip.InviteCode
import app.nonanona.feature.trip.TripId

/** Android 접근성 트리에서 제목 탐색과 송금 행의 읽기 순서를 확인한다. */
@OptIn(ExperimentalComposeUiApi::class)
class SectionHeadingsInstrumentation : Instrumentation() {
    private enum class Screen { Home, Ledger, Preview, Final }

    private val screen = mutableStateOf(Screen.Home)
    private val ledger = RoomLedger(TripId("test-trip"), "가상 여행방", false, 0, true, MemberId("test-host"), emptyList(), emptyList())
    private val members =
        listOf(
            LedgerMember(ledger.me, "가나", true),
            LedgerMember(MemberId("recipient-1"), "다라", false),
            LedgerMember(MemberId("recipient-2"), "마바", false),
        )
    private val transfers = listOf(Transfer(ledger.me, members[1].id, 21000), Transfer(ledger.me, members[2].id, 13000))

    override fun onCreate(arguments: Bundle) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        val intent = Intent(targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val activity = startActivitySync(intent)
        val failures = mutableListOf<String>()
        try {
            checkHeadings(failures, R.string.drafts_section, R.string.invite_card_title, R.string.trips_section)
            runOnMainSync { screen.value = Screen.Ledger }
            checkHeadings(failures, R.string.room_members, R.string.room_expenses)
            runOnMainSync { screen.value = Screen.Preview }
            checkHeadings(failures, R.string.settlement_preview_title, R.string.settlement_transfers)
            checkTransferRows(failures, "preview")
            runOnMainSync { screen.value = Screen.Final }
            checkHeadings(failures, R.string.settlement_final_title, R.string.settlement_transfers)
            checkTransferRows(failures, "final")
        } finally {
            runOnMainSync { activity.finish() }
        }
        finish(
            if (failures.isEmpty()) Activity.RESULT_OK else Activity.RESULT_CANCELED,
            Bundle().apply {
                putString(
                    "stream",
                    if (failures.isEmpty()) "PASS section headings\nPASS settlement transfer rows\n" else failures.joinToString("\n"),
                )
            },
        )
    }

    override fun callActivityOnCreate(
        activity: Activity,
        bundle: Bundle?,
    ) {
        super.callActivityOnCreate(activity, bundle)
        (activity as MainActivity).setContent {
            NonanonaTheme {
                when (screen.value) {
                    Screen.Ledger -> {
                        RoomLedgerScreen(
                            ledger = ledger,
                            localDraftCount = 0,
                            loading = false,
                            failure = null,
                            snackbarHostState = null,
                            onReview = {},
                            onSettlement = {},
                            onRefresh = {},
                            onBack = null,
                        )
                    }

                    Screen.Preview, Screen.Final -> {
                        val final = screen.value == Screen.Final
                        Box(Modifier.semantics { testTagsAsResourceId = true }) {
                            SettlementScreen(
                                ledger = ledger.copy(members = members),
                                preview = if (final) null else SettlementPreview(0, false, true, 0, 34000, transfers, emptyList()),
                                final = if (final) finalSettlement() else null,
                                state = null,
                                refreshed = false,
                                snackbarHostState = null,
                                onFinalize = {},
                                onBack = {},
                            )
                        }
                    }

                    Screen.Home -> {
                        HomeScreen(
                            state =
                                AppUiState(
                                    session = AccountSession(AccountId("test-host"), "가상 방장"),
                                    pendingInvite = PendingInvite(InviteCode("TESTINVITE"), 0),
                                ),
                            snackbarHostState = null,
                            selectedDraftId = null,
                            onPickPhotos = {},
                            onPickPdfs = {},
                            onOpenDraft = {},
                            onOpenInvite = {},
                        )
                    }
                }
            }
        }
    }

    private fun finalSettlement() =
        FinalSettlement(
            id = "test-final",
            version = 1,
            finalizedAt = "2026-11-30T00:00:00Z",
            reviewedRevision = 0,
            ruleVersion = "test",
            snapshotSha256 = "0".repeat(64),
            members = members,
            expenses = emptyList(),
            includedTotalKrw = 34000,
            transfers = transfers,
            excluded = emptyList(),
        )

    private fun checkHeadings(
        failures: MutableList<String>,
        vararg labels: Int,
    ) {
        for (label in labels) {
            val text = targetContext.getString(label)
            val deadline = SystemClock.uptimeMillis() + 5_000
            var node: AccessibilityNodeInfo?
            do {
                node = uiAutomation.rootInActiveWindow?.let { findNode(it) { node -> node.text?.toString() == text } }
                if (node?.isHeading != true) SystemClock.sleep(50)
            } while (node?.isHeading != true && SystemClock.uptimeMillis() < deadline)

            if (node?.isHeading != true) {
                failures += "FAIL heading '$text': ${if (node == null) "missing node" else "heading=false"}"
            }
        }
    }

    private fun checkTransferRows(
        failures: MutableList<String>,
        stage: String,
    ) {
        val root = uiAutomation.rootInActiveWindow
        for ((index, expected) in listOf("가나 → 다라, 21,000원", "가나 → 마바, 13,000원").withIndex()) {
            val tag = "transfer_${index + 1}"
            val row = root?.let { findNode(it) { node -> node.viewIdResourceName == tag } }
            if (row == null || row.contentDescription?.toString() != expected || !row.text.isNullOrEmpty() || row.childCount != 0) {
                failures +=
                    "FAIL $stage $tag: expected '$expected' on one node; got ${row?.contentDescription}, text=${row?.text}, children=${row?.childCount}"
            }
        }
    }

    private fun findNode(
        node: AccessibilityNodeInfo,
        matches: (AccessibilityNodeInfo) -> Boolean,
    ): AccessibilityNodeInfo? {
        if (matches(node)) return node
        return (0 until node.childCount).firstNotNullOfOrNull { node.getChild(it)?.let { child -> findNode(child, matches) } }
    }
}
