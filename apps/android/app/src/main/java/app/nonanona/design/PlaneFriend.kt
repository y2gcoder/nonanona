package app.nonanona.design

import androidx.annotation.DrawableRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

@Composable
internal fun PlaneFriend(
    @DrawableRes artwork: Int,
    size: Dp,
) {
    Image(painterResource(artwork), contentDescription = null, modifier = Modifier.size(size))
}

@Composable
internal fun AmountWithFriend(
    amount: String,
    @DrawableRes artwork: Int?,
    artworkSize: Dp,
    content: @Composable () -> Unit,
) {
    if (artwork == null) {
        content()
        return
    }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val density = LocalDensity.current
        // 짧은 창과 큰 글자에서는 세로 공간을 남기고, 금액은 그림 옆에서 줄바꿈되지 않게 한다.
        val hasRoom = maxWidth >= 280.dp && LocalWindowInfo.current.containerDpSize.height >= 480.dp && density.fontScale < 1.5f
        val fitsAmount =
            hasRoom &&
                rememberTextMeasurer().measure(amount, style = DesignTypography.amountHero, softWrap = false).size.width <=
                with(density) { constraints.maxWidth - artworkSize.roundToPx() - Spacing.s.roundToPx() }
        if (fitsAmount) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(Spacing.s),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.weight(1f)) { content() }
                PlaneFriend(artwork, artworkSize)
            }
        } else {
            content()
        }
    }
}
