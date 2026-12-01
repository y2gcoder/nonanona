package app.nonanona.design

import androidx.annotation.DrawableRes
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.nonanona.R

@Composable
fun SummaryCard(
    label: String,
    amount: String,
    modifier: Modifier = Modifier,
    detail: String? = null,
    emphasizesDetail: Boolean = false,
    status: String? = null,
    settlement: Boolean = false,
    @DrawableRes artwork: Int? = null,
) {
    val colors = MaterialTheme.designColors
    val fill = if (settlement) colors.settlementSummary else colors.brand
    val foreground = if (settlement) colors.onSettlementSummary else colors.onBrand
    val supporting = if (settlement) colors.onSettlementSummarySoft else colors.onBrandSoft
    Surface(
        modifier = modifier.fillMaxWidth(),
        color = fill,
        contentColor = foreground,
        shape = RoundedCornerShape(DesignTokens.Radius.radiusXl),
    ) {
        Column(Modifier.padding(Spacing.m), verticalArrangement = Arrangement.spacedBy(Spacing.xs)) {
            Text(label, style = DesignTypography.supporting, color = supporting)
            AmountWithFriend(amount, artwork, 64.dp) {
                Text(amount, style = DesignTypography.amountHero)
            }
            detail?.let {
                Text(
                    it,
                    style = if (emphasizesDetail) DesignTypography.bodyStrong else DesignTypography.body,
                    color = if (emphasizesDetail) foreground else supporting,
                )
            }
            status?.let {
                Surface(
                    color = if (settlement) colors.settlementSummaryChip else supporting,
                    contentColor = if (settlement) foreground else fill,
                    shape = RoundedCornerShape(DesignTokens.Radius.radiusS),
                ) {
                    Text(
                        it,
                        modifier = Modifier.padding(horizontal = Spacing.s, vertical = Spacing.xs),
                        style = DesignTypography.status,
                    )
                }
            }
        }
    }
}

/** 화면 좌우 끝에 닿도록 가로 여백을 주는 본문 바깥에 둔다. */
@Composable
fun SectionBand(modifier: Modifier = Modifier) {
    Box(
        modifier
            .fillMaxWidth()
            .padding(vertical = Spacing.s)
            .height(DesignTokens.Size.bandHeight)
            .background(MaterialTheme.designColors.band),
    )
}

@DesignPreview
@Composable
internal fun SummaryCardPreview() {
    DesignPreviewFrame {
        SummaryCard(
            label = "포함한 지출",
            amount = "519,551원",
            detail = "확인 필요 1건 · 보류 1건",
            status = "미리보기 · 아직 확정 전",
            artwork = R.drawable.friend_on_sky,
        )
    }
}

@DesignPreview
@Composable
internal fun SectionBandPreview() {
    DesignPreviewFrame(padded = false) {
        Column {
            Text("정산", Modifier.padding(horizontal = Spacing.m), style = DesignTypography.sectionTitle)
            SectionBand()
            Text("지출", Modifier.padding(horizontal = Spacing.m), style = DesignTypography.sectionTitle)
        }
    }
}
