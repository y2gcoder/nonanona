package app.nonanona.design

import androidx.annotation.DrawableRes
import androidx.compose.foundation.Canvas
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

/** 송금표의 탑승권 요약. 상태와 내 금액을 보여 주고 점선 아래에 받는 사람을 안내한다. */
@Composable
fun TransferPass(
    status: String,
    label: String,
    amount: String,
    detail: String?,
    @DrawableRes artwork: Int,
    modifier: Modifier = Modifier,
    statusModifier: Modifier = Modifier,
    amountModifier: Modifier = Modifier,
) {
    val colors = MaterialTheme.designColors
    Surface(
        modifier = modifier.fillMaxWidth(),
        color = colors.settlementSummary,
        contentColor = colors.onSettlementSummary,
        shape = RoundedCornerShape(DesignTokens.Radius.radiusXl),
    ) {
        Column(Modifier.padding(vertical = Spacing.m)) {
            Text(
                text = status,
                modifier =
                    statusModifier
                        .padding(horizontal = Spacing.m)
                        .background(colors.settlementSummaryChip, RoundedCornerShape(DesignTokens.Radius.radiusS))
                        .padding(horizontal = Spacing.s, vertical = Spacing.xs),
                style = DesignTypography.status,
            )
            Box(Modifier.padding(horizontal = Spacing.m).padding(top = Spacing.s)) {
                AmountWithFriend(amount, artwork, 72.dp) {
                    Column(
                        modifier = amountModifier.semantics(mergeDescendants = true) {},
                        verticalArrangement = Arrangement.spacedBy(Spacing.xs),
                    ) {
                        Text(label, style = DesignTypography.supporting, color = colors.onSettlementSummarySoft)
                        Text(amount, style = DesignTypography.amountHero)
                    }
                }
            }
            if (detail != null) {
                Canvas(Modifier.fillMaxWidth().height(Spacing.m)) {
                    drawLine(
                        color = colors.onSettlementSummarySoft,
                        start = Offset(0f, center.y),
                        end = Offset(size.width, center.y),
                        strokeWidth = 2.dp.toPx(),
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(6.dp.toPx(), 4.dp.toPx())),
                    )
                    drawCircle(colors.background, radius = Spacing.s.toPx(), center = Offset(0f, center.y))
                    drawCircle(colors.background, radius = Spacing.s.toPx(), center = Offset(size.width, center.y))
                }
                Text(detail, modifier = Modifier.padding(horizontal = Spacing.m), style = DesignTypography.bodyStrong)
            }
        }
    }
}
