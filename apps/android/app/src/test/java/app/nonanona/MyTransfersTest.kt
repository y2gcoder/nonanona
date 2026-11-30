package app.nonanona

import app.nonanona.feature.settlement.MemberId
import app.nonanona.feature.settlement.MyTransfers
import app.nonanona.feature.settlement.Transfer
import org.junit.Assert.assertEquals
import org.junit.Test

class MyTransfersTest {
    private val me = MemberId("me")
    private val first = MemberId("first")
    private val second = MemberId("second")

    @Test
    fun sumsOnlyOutgoingTransfersAndKeepsFirstAppearanceOfEachRecipient() {
        val mine =
            MyTransfers(
                listOf(Transfer(first, me, 100), Transfer(me, second, 20), Transfer(me, first, 30), Transfer(me, second, 50)),
                me,
            )

        assertEquals(100L, mine.totalKrw)
        assertEquals(listOf(second, first), mine.recipients)
    }

    @Test
    fun receiverAndMemberWithNoTransfersBothHaveZeroOutgoing() {
        val incomingOnly = MyTransfers(listOf(Transfer(first, me, 100)), me)
        val noTransfers = MyTransfers(emptyList(), me)

        assertEquals(0L, incomingOnly.totalKrw)
        assertEquals(emptyList<MemberId>(), incomingOnly.recipients)
        assertEquals(0L, noTransfers.totalKrw)
        assertEquals(emptyList<MemberId>(), noTransfers.recipients)
    }
}
