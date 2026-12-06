package app.nonanona

import app.nonanona.feature.receiptimport.BookingCodes
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/** 예약·확인 코드 규칙(#142)의 라벨·코드 모양이 공통 가림 표(`common-policy.json`의 `bookingCode`)와 같다(iOS와 같은 확인). */
class BookingCodesTest {
    @Test
    fun rulesMatchSharedPolicy() {
        val rule = JSONObject(File("../../fixtures/masking/common-policy.json").readText()).getJSONObject("bookingCode")

        fun strings(name: String): List<String> = rule.getJSONArray(name).let { a: JSONArray -> List(a.length()) { a.getString(it) } }
        assertEquals(strings("labels"), BookingCodes.LABELS)
        assertEquals(rule.getString("code"), BookingCodes.CODE)
        assertEquals(strings("status"), BookingCodes.STATUS)
        assertEquals(strings("stopwords").toSet(), BookingCodes.STOPWORDS)
    }
}
