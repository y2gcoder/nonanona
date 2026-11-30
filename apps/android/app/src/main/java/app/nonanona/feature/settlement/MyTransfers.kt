package app.nonanona.feature.settlement

/** 서버 송금 중 내 발신 합과 받는 사람을 송금표 순서대로 보여 준다. */
internal class MyTransfers(
    transfers: List<Transfer>,
    me: MemberId,
) {
    private val outgoing = transfers.filter { it.from == me }
    val totalKrw = outgoing.sumOf { it.krw }
    val recipients = outgoing.map { it.to }.distinct()
}
