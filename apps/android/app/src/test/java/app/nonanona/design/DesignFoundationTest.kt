package app.nonanona.design

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.nonanona.R
import org.junit.Assert.assertEquals
import org.junit.Test
import java.text.Normalizer

class DesignFoundationTest {
    @Test
    fun materialRolesUseTheActivePalette() {
        for (darkTheme in listOf(false, true)) {
            val (scheme, tokens) = themeColors(darkTheme)
            assertEquals(if (darkTheme) Color(0xFF80BFF0) else Color(0xFFA8DBFF), tokens.settlementSummary)
            assertEquals(Color(0xFF1D2B45), tokens.onSettlementSummary)
            assertEquals(tokens.background, scheme.surface)
            assertEquals(tokens.ink, scheme.primary)
            assertEquals(tokens.onInk, scheme.onPrimary)
            assertEquals(tokens.container, scheme.surfaceContainer)
            assertEquals(tokens.line, scheme.outlineVariant)
            assertEquals(tokens.error, scheme.error)
            assertEquals(tokens.errorSoft, scheme.errorContainer)
            assertEquals(tokens.scrim, scheme.scrim)
            assertEquals(if (darkTheme) DesignTokens.darkColors else DesignTokens.lightColors, tokens)
        }
    }

    @Test
    fun typographyRetainsTokenMetricsAndTabularFigures() {
        val styles =
            with(DesignTokens.Typography) {
                listOf(
                    amount to DesignTypography.amount,
                    amountHero to DesignTypography.amountHero,
                    body to DesignTypography.body,
                    bodyStrong to DesignTypography.bodyStrong,
                    button to DesignTypography.button,
                    chip to DesignTypography.chip,
                    heading to DesignTypography.heading,
                    routeCode to DesignTypography.routeCode,
                    rowTitle to DesignTypography.rowTitle,
                    screenTitle to DesignTypography.screenTitle,
                    sectionTitle to DesignTypography.sectionTitle,
                    status to DesignTypography.status,
                    supporting to DesignTypography.supporting,
                )
            }
        for ((token, style) in styles) {
            assertEquals(token.fontSize, style.fontSize)
            assertEquals(token.lineHeight, style.lineHeight)
            assertEquals(token.fontWeight, style.fontWeight)
            assertEquals(token.letterSpacing, style.letterSpacing)
        }
        assertEquals("tnum", DesignTypography.amount.fontFeatureSettings)
        assertEquals("tnum", DesignTypography.amountHero.fontFeatureSettings)
        assertEquals(Pretendard, DesignTypography.body.fontFamily)
        assertEquals(FontFamily.Monospace, DesignTypography.routeCode.fontFamily)
    }

    @Test
    fun materialTypographyUsesTheDesignRoles() {
        with(NonanonaTypography) {
            assertEquals(DesignTypography.amountHero, displayLarge)
            assertEquals(DesignTypography.heading, displayMedium)
            assertEquals(DesignTypography.heading, displaySmall)
            assertEquals(DesignTypography.heading, headlineLarge)
            assertEquals(DesignTypography.screenTitle, headlineMedium)
            assertEquals(DesignTypography.screenTitle, headlineSmall)
            assertEquals(DesignTypography.sectionTitle, titleLarge)
            assertEquals(DesignTypography.sectionTitle, titleMedium)
            assertEquals(DesignTypography.rowTitle, titleSmall)
            assertEquals(DesignTypography.body, bodyLarge)
            assertEquals(DesignTypography.supporting, bodyMedium)
            assertEquals(DesignTypography.supporting, bodySmall)
            assertEquals(DesignTypography.button, labelLarge)
            assertEquals(DesignTypography.status, labelMedium)
            assertEquals(DesignTypography.status, labelSmall)
        }
    }

    @Test
    fun pretendardPairsEachFontResourceWithItsWeight() {
        assertEquals(
            FontFamily(
                Font(R.font.pretendard_regular, FontWeight.Normal),
                Font(R.font.pretendard_bold, FontWeight.Bold),
                Font(R.font.pretendard_extra_bold, FontWeight.ExtraBold),
            ),
            Pretendard,
        )
    }

    @Test
    fun sendButtonUsesTheKoreanSubjectParticle() {
        assertEquals("가나가 다라에게 136,030원 보내기", sendButtonAccessibilityText("가나", "다라", "136,030원"))
        assertEquals("수빈이 다라에게 136,030원 보내기", sendButtonAccessibilityText("수빈", "다라", "136,030원"))
        for ((name, particle) in listOf("수빈" to "이", "가나" to "가")) {
            val decomposed = Normalizer.normalize(name, Normalizer.Form.NFD)
            assertEquals("$decomposed$particle 다라에게 136,030원 보내기", sendButtonAccessibilityText(decomposed, "다라", "136,030원"))
        }
        assertEquals("Alex이(가) 다라에게 136,030원 보내기", sendButtonAccessibilityText("Alex", "다라", "136,030원"))
        assertEquals("이(가) 다라에게 136,030원 보내기", sendButtonAccessibilityText("", "다라", "136,030원"))
    }

    @Test
    fun inputBorderDistinguishesKeyboardFocusAndKeepsErrorColor() {
        for (palette in listOf(DesignTokens.lightColors, DesignTokens.darkColors)) {
            fun border(
                active: Boolean,
                keyboard: Boolean,
                error: Boolean,
            ) = InputBorder.forState(palette, isActive = active, keyboardFocused = keyboard, hasError = error)

            assertEquals(InputBorder(Color.Transparent, 1.dp), border(active = false, keyboard = false, error = false))
            assertEquals(InputBorder(palette.error, 1.dp), border(active = false, keyboard = false, error = true))
            assertEquals(InputBorder(palette.ink, 1.dp), border(active = true, keyboard = false, error = false))
            assertEquals(InputBorder(palette.error, 1.dp), border(active = true, keyboard = false, error = true))
            assertEquals(InputBorder(palette.focus, 2.dp), border(active = true, keyboard = true, error = false))
            assertEquals(InputBorder(palette.error, 2.dp), border(active = true, keyboard = true, error = true))
            assertEquals(InputBorder(palette.focus, 2.dp), border(active = false, keyboard = true, error = false))
            assertEquals(InputBorder(palette.error, 2.dp), border(active = false, keyboard = true, error = true))
        }
    }

    @Test
    fun categoryIconMatchesItsSymbolAndColorPairInBothThemes() {
        for (palette in listOf(DesignTokens.lightColors, DesignTokens.darkColors)) {
            assertEquals(
                CategoryAppearance(R.drawable.ic_category_lodging, palette.catSky, palette.catSkyBg),
                ExpenseCategory.Lodging.appearance(palette),
            )
            assertEquals(
                CategoryAppearance(R.drawable.ic_category_transport, palette.catLime, palette.catLimeBg),
                ExpenseCategory.Transport.appearance(palette),
            )
            assertEquals(
                CategoryAppearance(R.drawable.ic_category_food_drink, palette.catApricot, palette.catApricotBg),
                ExpenseCategory.FoodDrink.appearance(palette),
            )
            assertEquals(
                CategoryAppearance(R.drawable.ic_category_shopping, palette.catViolet, palette.catVioletBg),
                ExpenseCategory.Shopping.appearance(palette),
            )
            assertEquals(
                CategoryAppearance(R.drawable.ic_category_other, palette.catOther, palette.catOtherBg),
                ExpenseCategory.Other.appearance(palette),
            )
        }
    }
}
