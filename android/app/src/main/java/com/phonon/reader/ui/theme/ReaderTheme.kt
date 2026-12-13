package com.phonon.reader.ui.theme

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import com.phonon.reader.model.ReaderThemeId
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.shaders.rememberSystemMotionScale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

@Immutable
data class ReaderPalette(
    val id: ReaderThemeId,
    val label: String,
    val isDark: Boolean,
    val bg: Color,
    val surface: Color,
    val surfaceAlt: Color,
    val border: Color,
    val text: Color,
    val textMuted: Color,
    val accent: Color,
    val accentFg: Color,
    val playbackAccent: Color,
    val highlightBg: Color,
    val highlightFg: Color,
    val readerBg: Color,
    val readerFg: Color,
    val badgeOkBg: Color,
    val badgeOkFg: Color,
    val badgeWarnBg: Color,
    val badgeWarnFg: Color,
    val glassSurface: Color,
    val glassBorder: Color,
    val auroraSecondary: Color,
    val amoledFactor: Float = 0f
)

object ReaderPalettes {
    val Dark = ReaderPalette(
        id = ReaderThemeId.DARK,
        label = "Obsidian Dark",
        isDark = true,
        bg = Color(0xFF0A1113),
        surface = Color(0xFF141F22),
        surfaceAlt = Color(0xFF1E2D31),
        border = Color(0xFF314448),
        text = Color(0xFFF8FAFC),
        textMuted = Color(0xFFA6B9BC),
        accent = Color(0xFF7BE8CA),
        accentFg = Color(0xFF091416),
        playbackAccent = Color(0xFF6FE7C8),
        highlightBg = Color(0xFF1D463F),
        highlightFg = Color(0xFFF8FAFC),
        readerBg = Color(0xFF0C1416),
        readerFg = Color(0xFFF1F6F8),
        badgeOkBg = Color(0xFF122A38),
        badgeOkFg = Color(0xFF7DD3FC),
        badgeWarnBg = Color(0xFF3A2811),
        badgeWarnFg = Color(0xFFFCD34D),
        glassSurface = Color(0xCC142124),
        glassBorder = Color(0x3D9FE8D6),
        auroraSecondary = Color(0xFF38BDF8),
        amoledFactor = 0f
    )

    val Amoled = Dark.copy(
        id = ReaderThemeId.AMOLED,
        label = "AMOLED",
        bg = Color(0xFF000000),
        surface = Color(0xFF0B1014),
        surfaceAlt = Color(0xFF141B22),
        border = Color(0xFF212B38),
        readerBg = Color(0xFF000000),
        glassSurface = Color(0xD90A0F14),
        glassBorder = Color(0x387BE8CA),
        auroraSecondary = Color(0xFF60A5FA),
        amoledFactor = 1f
    )

    val Light = ReaderPalette(
        id = ReaderThemeId.LIGHT,
        label = "Editorial Light",
        isDark = false,
        bg = Color(0xFFF4F6F1),
        surface = Color(0xFFFFFFFF),
        surfaceAlt = Color(0xFFE6EEEA),
        border = Color(0xFFD2DCE4),
        text = Color(0xFF16202A),
        textMuted = Color(0xFF566476),
        accent = Color(0xFF0A6A55),
        accentFg = Color(0xFFFFFFFF),
        playbackAccent = Color(0xFF0B745D),
        highlightBg = Color(0xFFC8EEDD),
        highlightFg = Color(0xFF0D3B31),
        readerBg = Color(0xFFFCFDFB),
        readerFg = Color(0xFF1B2636),
        badgeOkBg = Color(0xFFDCFCE7),
        badgeOkFg = Color(0xFF166534),
        badgeWarnBg = Color(0xFFFEF3C7),
        badgeWarnFg = Color(0xFF92400E),
        glassSurface = Color(0xE6FFFFFF),
        glassBorder = Color(0x400A6A55),
        auroraSecondary = Color(0xFF38B2AC),
        amoledFactor = 0f
    )

    val Sepia = ReaderPalette(
        id = ReaderThemeId.SEPIA,
        label = "Warm Sepia",
        isDark = false,
        bg = Color(0xFFEDE2CF),
        surface = Color(0xFFF8F0E2),
        surfaceAlt = Color(0xFFE5D8C1),
        border = Color(0xFFCDBEA1),
        text = Color(0xFF35291D),
        textMuted = Color(0xFF6E5B48),
        accent = Color(0xFFA24F26),
        accentFg = Color(0xFFFFFFFF),
        playbackAccent = Color(0xFFAE572B),
        highlightBg = Color(0xFFF0D098),
        highlightFg = Color(0xFF26190D),
        readerBg = Color(0xFFFAF4E7),
        readerFg = Color(0xFF32261A),
        badgeOkBg = Color(0xFFDAE8D3),
        badgeOkFg = Color(0xFF245027),
        badgeWarnBg = Color(0xFFF3DCB0),
        badgeWarnFg = Color(0xFF7A4813),
        glassSurface = Color(0xE6F8EFE0),
        glassBorder = Color(0x44A24F26),
        auroraSecondary = Color(0xFFD97706),
        amoledFactor = 0f
    )

    fun forId(id: ReaderThemeId): ReaderPalette = when (id) {
        ReaderThemeId.DARK -> Dark
        ReaderThemeId.AMOLED -> Amoled
        ReaderThemeId.LIGHT -> Light
        ReaderThemeId.SEPIA -> Sepia
    }

    val all: List<ReaderPalette> = listOf(Dark, Amoled, Light, Sepia)

    /**
     * Pure-Kotlin optical palette interpolation between two ReaderPalettes.
     * Smoothly blends all 20 color slots and `amoledFactor` for zero-cut theme transitions.
     */
    fun lerpPalette(start: ReaderPalette, stop: ReaderPalette, fraction: Float): ReaderPalette {
        val t = if (fraction.isFinite()) fraction.coerceIn(0f, 1f) else 1f
        val activeMeta = if (t < 0.5f) start else stop
        return ReaderPalette(
            id = activeMeta.id,
            label = activeMeta.label,
            isDark = activeMeta.isDark,
            bg = lerp(start.bg, stop.bg, t),
            surface = lerp(start.surface, stop.surface, t),
            surfaceAlt = lerp(start.surfaceAlt, stop.surfaceAlt, t),
            border = lerp(start.border, stop.border, t),
            text = lerp(start.text, stop.text, t),
            textMuted = lerp(start.textMuted, stop.textMuted, t),
            accent = lerp(start.accent, stop.accent, t),
            accentFg = lerp(start.accentFg, stop.accentFg, t),
            playbackAccent = lerp(start.playbackAccent, stop.playbackAccent, t),
            highlightBg = lerp(start.highlightBg, stop.highlightBg, t),
            highlightFg = lerp(start.highlightFg, stop.highlightFg, t),
            readerBg = lerp(start.readerBg, stop.readerBg, t),
            readerFg = lerp(start.readerFg, stop.readerFg, t),
            badgeOkBg = lerp(start.badgeOkBg, stop.badgeOkBg, t),
            badgeOkFg = lerp(start.badgeOkFg, stop.badgeOkFg, t),
            badgeWarnBg = lerp(start.badgeWarnBg, stop.badgeWarnBg, t),
            badgeWarnFg = lerp(start.badgeWarnFg, stop.badgeWarnFg, t),
            glassSurface = lerp(start.glassSurface, stop.glassSurface, t),
            glassBorder = lerp(start.glassBorder, stop.glassBorder, t),
            auroraSecondary = lerp(start.auroraSecondary, stop.auroraSecondary, t),
            amoledFactor = (start.amoledFactor + (stop.amoledFactor - start.amoledFactor) * t).coerceIn(0f, 1f)
        )
    }

    /** Pure-Kotlin WCAG relative luminance for unit-tested contrast verification. */
    fun relativeLuminance(color: Color): Float {
        fun channel(c: Float): Float {
            val v = c.coerceIn(0f, 1f)
            return if (v <= 0.03928f) v / 12.92f else ((v + 0.055f) / 1.055f).pow(2.4f)
        }
        return 0.2126f * channel(color.red) + 0.7152f * channel(color.green) + 0.0722f * channel(color.blue)
    }

    /** Pure-Kotlin WCAG contrast ratio (>= 1.0) between two Compose Colors. */
    fun contrastRatio(foreground: Color, background: Color): Float {
        val l1 = relativeLuminance(foreground)
        val l2 = relativeLuminance(background)
        val lighter = max(l1, l2)
        val darker = min(l1, l2)
        return (lighter + 0.05f) / (darker + 0.05f)
    }
}

val LocalReaderPalette = staticCompositionLocalOf { ReaderPalettes.Dark }

/**
 * Spring-driven optical palette morphing across all 20 color slots + `amoledFactor`.
 * Snaps immediately in 0ms when `reducedMotion` is active; otherwise melts via coordinated
 * non-bouncy optical springs without 1-frame cuts.
 */
@Composable
fun rememberAnimatedReaderPalette(
    target: ReaderPalette,
    reducedMotion: Boolean
): ReaderPalette {
    val colorSpec = remember(reducedMotion) {
        if (reducedMotion) {
            snap()
        } else {
            spring<Color>(
                dampingRatio = Spring.DampingRatioNoBouncy,
                stiffness = Spring.StiffnessMediumLow
            )
        }
    }
    val floatSpec = remember(reducedMotion) {
        if (reducedMotion) {
            snap()
        } else {
            spring<Float>(
                dampingRatio = Spring.DampingRatioNoBouncy,
                stiffness = Spring.StiffnessMediumLow
            )
        }
    }

    val bg by animateColorAsState(target.bg, colorSpec, label = "palette_bg")
    val surface by animateColorAsState(target.surface, colorSpec, label = "palette_surface")
    val surfaceAlt by animateColorAsState(target.surfaceAlt, colorSpec, label = "palette_surfaceAlt")
    val border by animateColorAsState(target.border, colorSpec, label = "palette_border")
    val text by animateColorAsState(target.text, colorSpec, label = "palette_text")
    val textMuted by animateColorAsState(target.textMuted, colorSpec, label = "palette_textMuted")
    val accent by animateColorAsState(target.accent, colorSpec, label = "palette_accent")
    val accentFg by animateColorAsState(target.accentFg, colorSpec, label = "palette_accentFg")
    val playbackAccent by animateColorAsState(target.playbackAccent, colorSpec, label = "palette_playbackAccent")
    val highlightBg by animateColorAsState(target.highlightBg, colorSpec, label = "palette_highlightBg")
    val highlightFg by animateColorAsState(target.highlightFg, colorSpec, label = "palette_highlightFg")
    val readerBg by animateColorAsState(target.readerBg, colorSpec, label = "palette_readerBg")
    val readerFg by animateColorAsState(target.readerFg, colorSpec, label = "palette_readerFg")
    val badgeOkBg by animateColorAsState(target.badgeOkBg, colorSpec, label = "palette_badgeOkBg")
    val badgeOkFg by animateColorAsState(target.badgeOkFg, colorSpec, label = "palette_badgeOkFg")
    val badgeWarnBg by animateColorAsState(target.badgeWarnBg, colorSpec, label = "palette_badgeWarnBg")
    val badgeWarnFg by animateColorAsState(target.badgeWarnFg, colorSpec, label = "palette_badgeWarnFg")
    val glassSurface by animateColorAsState(target.glassSurface, colorSpec, label = "palette_glassSurface")
    val glassBorder by animateColorAsState(target.glassBorder, colorSpec, label = "palette_glassBorder")
    val auroraSecondary by animateColorAsState(target.auroraSecondary, colorSpec, label = "palette_auroraSecondary")
    val amoledFactor by animateFloatAsState(target.amoledFactor, floatSpec, label = "palette_amoledFactor")

    return ReaderPalette(
        id = target.id,
        label = target.label,
        isDark = target.isDark,
        bg = bg,
        surface = surface,
        surfaceAlt = surfaceAlt,
        border = border,
        text = text,
        textMuted = textMuted,
        accent = accent,
        accentFg = accentFg,
        playbackAccent = playbackAccent,
        highlightBg = highlightBg,
        highlightFg = highlightFg,
        readerBg = readerBg,
        readerFg = readerFg,
        badgeOkBg = badgeOkBg,
        badgeOkFg = badgeOkFg,
        badgeWarnBg = badgeWarnBg,
        badgeWarnFg = badgeWarnFg,
        glassSurface = glassSurface,
        glassBorder = glassBorder,
        auroraSecondary = auroraSecondary,
        amoledFactor = amoledFactor.coerceIn(0f, 1f)
    )
}

@Composable
fun PhononReaderTheme(
    themeId: ReaderThemeId,
    content: @Composable () -> Unit
) {
    val motionScale = rememberSystemMotionScale()
    val reducedMotion = motionScale == 0f
    val targetPalette = ReaderPalettes.forId(themeId)
    val palette = rememberAnimatedReaderPalette(
        target = targetPalette,
        reducedMotion = reducedMotion
    )
    val colorScheme = if (palette.isDark) {
        darkColorScheme(
            primary = palette.accent,
            onPrimary = palette.accentFg,
            secondary = palette.playbackAccent,
            onSecondary = palette.accentFg,
            background = palette.bg,
            onBackground = palette.text,
            surface = palette.surface,
            onSurface = palette.text,
            surfaceVariant = palette.surfaceAlt,
            onSurfaceVariant = palette.textMuted,
            surfaceContainerHigh = palette.surface,
            outline = palette.border
        )
    } else {
        lightColorScheme(
            primary = palette.accent,
            onPrimary = palette.accentFg,
            secondary = palette.playbackAccent,
            onSecondary = palette.accentFg,
            background = palette.bg,
            onBackground = palette.text,
            surface = palette.surface,
            onSurface = palette.text,
            surfaceVariant = palette.surfaceAlt,
            onSurfaceVariant = palette.textMuted,
            surfaceContainerHigh = palette.surface,
            outline = palette.border
        )
    }

    CompositionLocalProvider(
        LocalReaderPalette provides palette,
        LocalSystemMotionScale provides motionScale
    ) {
        MaterialTheme(
            colorScheme = colorScheme,
            content = content
        )
    }
}
