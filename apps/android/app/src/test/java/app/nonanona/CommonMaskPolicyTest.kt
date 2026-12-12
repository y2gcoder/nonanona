package app.nonanona

import app.nonanona.feature.receiptimport.MaskDoubt
import app.nonanona.feature.receiptimport.Masking
import app.nonanona.feature.receiptimport.NumberSpan
import app.nonanona.feature.receiptimport.OcrLine
import app.nonanona.feature.receiptimport.OcrProposal
import app.nonanona.feature.receiptimport.OcrResult
import app.nonanona.feature.receiptimport.OcrTiles
import app.nonanona.feature.receiptimport.ProposalBuilder
import app.nonanona.feature.receiptimport.SensitiveText
import app.nonanona.feature.receiptimport.covers
import app.nonanona.feature.receiptimport.rereadLeaks
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File
import kotlin.math.ceil
import kotlin.math.floor

class CommonMaskPolicyTest {
    @Test
    fun sharedContract() {
        val fixture = File("../../fixtures/masking/common-policy.json")
        val table = JSONObject(fixture.readText())
        assertEquals(1, table.getInt("version"))
        val coverage = JSONObject()
        val failures =
            table
                .getJSONArray("cases")
                .objects()
                .flatMap { checkCase(table, it, coverage) }
                .toSet()
        // 가림 감소 비교(`apps/fixtures/masking/check_mask_growth.py`)용으로 줄 상자마다 덮인 픽셀과 안내를 쓴다.
        System.getenv("MASK_COVERAGE_OUT")?.let { File(it).writeText(coverage.toString()) }
        assertEquals(
            "New failures: ${(failures - knownFailures).sorted()}\nFixed failures: ${(knownFailures - failures).sorted()}",
            knownFailures,
            failures,
        )
    }

    private fun checkCase(
        table: JSONObject,
        case: JSONObject,
        coverage: JSONObject,
    ): List<String> {
        val id = case.getString("id")
        val size = case.optJSONArray("size") ?: table.getJSONArray("size")
        val width = size.getInt(0)
        val height = size.getInt(1)
        val header = table.getJSONArray("header").objects()
        val tiles = case.optJSONArray("tiles")
        val ocr =
            if (tiles == null) {
                readLines(width, height, header + case.getJSONArray("lines").objects())
            } else {
                val parts =
                    tiles.objects().map { part ->
                        val tile = OcrTiles.Tile(part.getInt("top"), part.getInt("height"))
                        tile to readLines(width, tile.height, part.getJSONArray("lines").objects())
                    }
                val headerTile = OcrTiles.Tile(0, height) to readLines(width, height, header)
                OcrTiles.merge(width, height, listOf(headerTile) + parts)
            }
        val proposal = ProposalBuilder.make(ocr)
        // `select`: 검토 화면에서 사용자가 추천 밖에서 더 켠 줄(글자로 찾는다). 사용자 띠는 더하지 않는다.
        val suggested = proposal.suggestedMaskLineIds.toSet()
        val userLines =
            case
                .optJSONArray("select")
                ?.let { texts ->
                    (0 until texts.length()).map { i -> ocr.lines.single { it.text == texts.getString(i) }.id }
                }.orEmpty()
        val shapes = Masking.shapes(ocr.lines, suggested + userLines, suggested, width, height)
        val doubts = proposal.maskCheck.doubts.toMutableSet()
        case.optJSONArray("reread")?.let { lines ->
            if (rereadLeaks(proposal, shapes, readLines(width, height, lines.objects()))) {
                doubts += MaskDoubt.Reread
            }
        }
        val expected = case.getJSONObject("expect")
        val expectedDoubts =
            expected.getJSONArray("reasons").let { values ->
                (0 until values.length()).map { values.getString(it) }.toSet()
            }
        check(expected.getBoolean("needsReview") == expectedDoubts.isNotEmpty()) { id }
        val actualDoubts = doubts.map { it.wire }.toSet()
        // 줄 상자마다 상자 좌표와, 상자 안 픽셀(행 우선)이 덮였는지("1")를 적는다.
        val boxes = JSONArray()
        val pixels = JSONArray()
        for (line in ocr.lines) {
            val x0 = floor(line.x * width).toInt()
            val y0 = floor(line.y * height).toInt()
            val x1 = ceil((line.x + line.width) * width).toInt()
            val y1 = ceil((line.y + line.height) * height).toInt()
            boxes.put(JSONArray(listOf(x0, y0, x1, y1)))
            pixels.put(
                buildString {
                    for (y in y0 until y1) for (x in x0 until x1) append(if (shapes.covers(x + 0.5, y + 0.5)) '1' else '0')
                },
            )
        }
        coverage.put(id, JSONObject().put("boxes", boxes).put("pixels", pixels).put("reasons", JSONArray(actualDoubts.sorted())))
        return buildList {
            for ((key, masked) in listOf("masked" to true, "visible" to false)) {
                val regions = expected.getJSONObject(key)
                for (name in regions.keys()) {
                    val box = regions.getJSONArray(name)
                    val wrongPixel =
                        (box.getInt(1) until box.getInt(3)).any { y ->
                            (box.getInt(0) until box.getInt(2)).any { x ->
                                shapes.covers(x + 0.5, y + 0.5) != masked
                            }
                        }
                    if (wrongPixel) add("$id:$key.$name")
                }
            }
            addAll((expectedDoubts - actualDoubts).map { "$id:missing.$it" })
            addAll((actualDoubts - expectedDoubts).map { "$id:unexpected.$it" })
        }
    }

    private fun readLines(
        width: Int,
        height: Int,
        lines: List<JSONObject>,
    ) = OcrResult(
        width,
        height,
        lines.mapIndexed { id, line ->
            val box = line.getJSONArray("box")
            val l = box.getDouble(0) / width
            val t = box.getDouble(1) / height
            val r = box.getDouble(2) / width
            val b = box.getDouble(3) / height
            val corners =
                line.optJSONArray("corners")?.let { points ->
                    (0 until points.length()).flatMap {
                        val point = points.getJSONArray(it)
                        listOf(point.getDouble(0) / width, point.getDouble(1) / height)
                    }
                } ?: listOf(l, t, r, t, r, b, l, b)
            val text = line.getString("text")
            val words = line.optJSONArray("words")
            val numberBox =
                if (words != null && SensitiveText.isMixed(text)) {
                    NumberSpan.box(
                        words.objects().map { word -> word.getString("text") to word.getJSONArray("box").normalizedBox(width, height) },
                    )
                } else {
                    line.optJSONArray("numberBox")?.normalizedBox(width, height)
                }
            OcrLine(id, text, l, t, r - l, b - t, corners, numberBox)
        },
    ).let { withDateBoxes(it, lines) }

    private fun withDateBoxes(
        ocr: OcrResult,
        lines: List<JSONObject>,
    ): OcrResult {
        if (lines.none { it.has("dateBox") }) return ocr
        // 예전 가림 코드와도 같은 표를 비교한다. 생략 가능한 OCR 상자는 저장 형식으로 넘긴다.
        val proposal = JSONObject(ProposalBuilder.make(ocr).toJson())
        val savedLines = proposal.getJSONArray("lines")
        lines.forEachIndexed { i, line ->
            line.optJSONArray("dateBox")?.let { box ->
                savedLines.getJSONObject(i).put("dateBox", JSONArray(box.normalizedBox(ocr.pixelWidth, ocr.pixelHeight)))
            }
        }
        return OcrProposal.fromJson(proposal.toString()).ocr
    }

    private fun JSONArray.objects() = (0 until length()).map(::getJSONObject)

    private fun JSONArray.normalizedBox(
        width: Int,
        height: Int,
    ) = listOf(getDouble(0) / width, getDouble(1) / height, getDouble(2) / width, getDouble(3) / height)

    // 고친 동작의 단언 ID는 지운다. 다음 행 값의 소유 판단 차이는 #77·#79에서 iOS와 맞춘다.
    private val knownFailures =
        setOf(
            "table-flight-number-other-column-kept:visible.flight",
            "tilted-known-field-keeps-booking-fragment-mask:masked.fragment",
            "booking-overlay-keeps-other-column-flight:visible.other",
            "booking-overlay-keeps-other-column-flight:missing.unpairedLabel",
        )
}
