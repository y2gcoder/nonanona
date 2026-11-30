package app.nonanona

import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import androidx.activity.compose.setContent
import androidx.compose.runtime.mutableStateOf
import app.nonanona.design.NonanonaTheme
import app.nonanona.feature.account.AccountId
import app.nonanona.feature.account.AccountSession
import app.nonanona.feature.settlement.FinalSettlement
import app.nonanona.feature.settlement.MemberId
import app.nonanona.feature.settlement.RoomLedger
import app.nonanona.feature.settlement.RoomLedgerScreen
import app.nonanona.feature.settlement.SettlementPreview
import app.nonanona.feature.settlement.SettlementScreen
import app.nonanona.feature.trip.InviteCode
import app.nonanona.feature.trip.TripId

/** Android 접근성 트리에서 화면 읽기의 제목 탐색에 쓰이는 heading 속성을 확인한다. */
class SectionHeadingsInstrumentation : Instrumentation() {
    private enum class Screen { Home, Ledger, Preview, Final }

    private val screen = mutableStateOf(Screen.Home)
    private val ledger = RoomLedger(TripId("test-trip"), "가상 여행방", false, 0, true, MemberId("test-host"), emptyList(), emptyList())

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
            runOnMainSync { screen.value = Screen.Final }
            checkHeadings(failures, R.string.settlement_final_title, R.string.settlement_transfers)
        } finally {
            runOnMainSync { activity.finish() }
        }
        finish(
            if (failures.isEmpty()) Activity.RESULT_OK else Activity.RESULT_CANCELED,
            Bundle().apply { putString("stream", if (failures.isEmpty()) "PASS section headings\n" else failures.joinToString("\n")) },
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
                        SettlementScreen(
                            ledger = ledger,
                            preview = if (final) null else SettlementPreview(0, false, true, 0, 0, emptyList(), emptyList()),
                            final = if (final) emptyFinalSettlement() else null,
                            state = null,
                            refreshed = false,
                            snackbarHostState = null,
                            onFinalize = {},
                            onBack = {},
                        )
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
                            onOpenDraft = {},
                            onOpenInvite = {},
                        )
                    }
                }
            }
        }
    }

    private fun emptyFinalSettlement() =
        FinalSettlement(
            id = "test-final",
            version = 1,
            finalizedAt = "2026-11-30T00:00:00Z",
            reviewedRevision = 0,
            ruleVersion = "test",
            snapshotSha256 = "0".repeat(64),
            members = emptyList(),
            expenses = emptyList(),
            includedTotalKrw = 0,
            transfers = emptyList(),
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
                node = uiAutomation.rootInActiveWindow?.let { findText(it, text) }
                if (node?.isHeading != true) SystemClock.sleep(50)
            } while (node?.isHeading != true && SystemClock.uptimeMillis() < deadline)

            if (node?.isHeading != true) {
                failures += "FAIL heading '$text': ${if (node == null) "missing node" else "heading=false"}"
            }
        }
    }

    private fun findText(
        node: AccessibilityNodeInfo,
        text: String,
    ): AccessibilityNodeInfo? {
        if (node.text?.toString() == text) return node
        return (0 until node.childCount).firstNotNullOfOrNull { node.getChild(it)?.let { child -> findText(child, text) } }
    }
}
