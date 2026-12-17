package com.phonon.reader.ui.theme

import androidx.annotation.StringRes
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ProvideTextStyle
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
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.em
import com.phonon.reader.R
import com.phonon.reader.model.ReaderThemeId
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.shaders.rememberSystemMotionScale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

@Immutable
data class ReaderPalette(
    val id: ReaderThemeId,
    @StringRes val label: Int,
    @StringRes val tagline: Int,
    val isDark: Boolean,
    val bg: Color,
    val surface: Color,
    val surfaceAlt: Color,
    val border: Color,
    val text: Color,
    val textMuted: Color,
    val accent: Color,
    val accentFg: Color,
    val accentSecondary: Color,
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
    val auroraTertiary: Color,
    val foilAccent: Color,
    // Separate filled actions and progress graphics from small accent text on sand.
    val primary: Color = accent,
    val progressAccent: Color = playbackAccent,
    val amoledFactor: Float = 0f
) {
    val playbackFill: Color
        get() = if (id == ReaderThemeId.LIGHT) primary else playbackAccent

    // Keep small progress text legible against the animated dark fill.
    val exportLabelBackground: Color
        get() = if (id == ReaderThemeId.LIGHT) surface else surface.copy(alpha = 0.86f)

    fun coverProgressColor(dominant: Color?): Color =
        if (id == ReaderThemeId.LIGHT) progressAccent else dominant ?: playbackAccent
}

private object WarmEditorial {
    val background = Color(0xFFFAF6F0)
    val surface = Color(0xFFE8D8C8)
    val accent = Color(0xFFC17C60)
    val primary = Color(0xFF805747)
    val textPrimary = Color(0xFF282321)
}

object ReaderPalettes {
    // 1. DARK ("Obsidian Emerald") — Volcanic slate-ink, mint-jade, electric teal & lagoon aurora
    val Dark = ReaderPalette(
        id = ReaderThemeId.DARK,
        label = R.string.palette_dark_name,
        tagline = R.string.palette_dark_description,
        isDark = true,
        bg = Color(0xFF0B1214),
        surface = Color(0xFF131E22),
        surfaceAlt = Color(0xFF1C2B30),
        border = Color(0xFF2E444A),
        text = Color(0xFFF6FBFA),
        textMuted = Color(0xFFA3B9BD),
        accent = Color(0xFF6EE7B7),
        accentFg = Color(0xFF061512),
        accentSecondary = Color(0xFF2DD4BF),
        playbackAccent = Color(0xFF5EEAD4),
        highlightBg = Color(0xFF163F39),
        highlightFg = Color(0xFFF4FCF9),
        readerBg = Color(0xFF0D1518),
        readerFg = Color(0xFFEFF7F6),
        badgeOkBg = Color(0xFF112C38),
        badgeOkFg = Color(0xFF7DD3FC),
        badgeWarnBg = Color(0xFF3A2811),
        badgeWarnFg = Color(0xFFFCD34D),
        glassSurface = Color(0xCC132024),
        glassBorder = Color(0x426EE7B7),
        auroraSecondary = Color(0xFF2DD4BF),
        auroraTertiary = Color(0xFF0EA5E9),
        foilAccent = Color(0xFFA7F3D0),
        amoledFactor = 0f
    )

    // 2. AMOLED ("Abyssal OLED Neon") — True #000000 pitch-black, electric cyan-emerald & neon violet
    val Amoled = ReaderPalette(
        id = ReaderThemeId.AMOLED,
        label = R.string.palette_amoled_name,
        tagline = R.string.palette_amoled_description,
        isDark = true,
        bg = Color(0xFF000000),
        surface = Color(0xFF090E14),
        surfaceAlt = Color(0xFF121924),
        border = Color(0xFF222E40),
        text = Color(0xFFF5FAFF),
        textMuted = Color(0xFFA2B3C8),
        accent = Color(0xFF00F5D4),
        accentFg = Color(0xFF021110),
        accentSecondary = Color(0xFFB884FF),
        playbackAccent = Color(0xFF00E8C6),
        highlightBg = Color(0xFF133638),
        highlightFg = Color(0xFFF4FFFD),
        readerBg = Color(0xFF000000),
        readerFg = Color(0xFFF0F7FC),
        badgeOkBg = Color(0xFF0D2736),
        badgeOkFg = Color(0xFF67E8F9),
        badgeWarnBg = Color(0xFF33210D),
        badgeWarnFg = Color(0xFFFDE047),
        glassSurface = Color(0xDC080D14),
        glassBorder = Color(0x4200F5D4),
        auroraSecondary = Color(0xFF9B5DE5),
        auroraTertiary = Color(0xFF38BDF8),
        foilAccent = Color(0xFF80FFEA),
        amoledFactor = 1f
    )

    // 3. ABYSS ("Bioluminescent Abyss") — Mariana midnight indigo, bioluminescent cyan, orchid & sapphire
    val Abyss = ReaderPalette(
        id = ReaderThemeId.ABYSS,
        label = R.string.palette_abyss_name,
        tagline = R.string.palette_abyss_description,
        isDark = true,
        bg = Color(0xFF060A17),
        surface = Color(0xFF0E162B),
        surfaceAlt = Color(0xFF162240),
        border = Color(0xFF283A63),
        text = Color(0xFFEFF6FF),
        textMuted = Color(0xFF9FB4D9),
        accent = Color(0xFF00E5FF),
        accentFg = Color(0xFF03111C),
        accentSecondary = Color(0xFFC084FC),
        playbackAccent = Color(0xFF22D3EE),
        highlightBg = Color(0xFF112F54),
        highlightFg = Color(0xFFF0F7FF),
        readerBg = Color(0xFF080D1E),
        readerFg = Color(0xFFEFF6FF),
        badgeOkBg = Color(0xFF0F2948),
        badgeOkFg = Color(0xFF67E8F9),
        badgeWarnBg = Color(0xFF362318),
        badgeWarnFg = Color(0xFFFDBA74),
        glassSurface = Color(0xCC0D162C),
        glassBorder = Color(0x4500E5FF),
        auroraSecondary = Color(0xFFA855F7),
        auroraTertiary = Color(0xFF3B82F6),
        foilAccent = Color(0xFF7DD3FC),
        amoledFactor = 0.15f
    )

    // 4. SOLARIS ("Solaris Sunset") — Velvet desert-dusk plum-umber, molten coral, desert rose & saffron gold
    val Solaris = ReaderPalette(
        id = ReaderThemeId.SOLARIS,
        label = R.string.palette_solaris_name,
        tagline = R.string.palette_solaris_description,
        isDark = true,
        bg = Color(0xFF190C14),
        surface = Color(0xFF26131E),
        surfaceAlt = Color(0xFF351B2A),
        border = Color(0xFF542C41),
        text = Color(0xFFFFF6F0),
        textMuted = Color(0xFFD6B4C0),
        accent = Color(0xFFFF6B4A),
        accentFg = Color(0xFF140608),
        accentSecondary = Color(0xFFF472B6),
        playbackAccent = Color(0xFFFF825C),
        highlightBg = Color(0xFF4F202A),
        highlightFg = Color(0xFFFFF6F0),
        readerBg = Color(0xFF1C0E16),
        readerFg = Color(0xFFFFF6F0),
        badgeOkBg = Color(0xFF213328),
        badgeOkFg = Color(0xFF86EFAC),
        badgeWarnBg = Color(0xFF472813),
        badgeWarnFg = Color(0xFFFDE68A),
        glassSurface = Color(0xCC281320),
        glassBorder = Color(0x47FF6B4A),
        auroraSecondary = Color(0xFFF472B6),
        auroraTertiary = Color(0xFFFBBF24),
        foilAccent = Color(0xFFFCD34D),
        amoledFactor = 0f
    )

    // 5. SAKURA ("Cyber-Sakura Dusk") — Tokyo twilight violet, blossom magenta, glacier cyan & lavender
    val Sakura = ReaderPalette(
        id = ReaderThemeId.SAKURA,
        label = R.string.palette_sakura_name,
        tagline = R.string.palette_sakura_description,
        isDark = true,
        bg = Color(0xFF110E22),
        surface = Color(0xFF1B1633),
        surfaceAlt = Color(0xFF261F47),
        border = Color(0xFF3F356E),
        text = Color(0xFFFDF4FF),
        textMuted = Color(0xFFC2B5DF),
        accent = Color(0xFFFF4D8D),
        accentFg = Color(0xFF14050D),
        accentSecondary = Color(0xFF38BDF8),
        playbackAccent = Color(0xFFFF66A1),
        highlightBg = Color(0xFF3E1C4E),
        highlightFg = Color(0xFFFDF4FF),
        readerBg = Color(0xFF141028),
        readerFg = Color(0xFFFDF4FF),
        badgeOkBg = Color(0xFF152D42),
        badgeOkFg = Color(0xFF7DD3FC),
        badgeWarnBg = Color(0xFF3F2334),
        badgeWarnFg = Color(0xFFFBCFE8),
        glassSurface = Color(0xCC1C1636),
        glassBorder = Color(0x47FF4D8D),
        auroraSecondary = Color(0xFF38BDF8),
        auroraTertiary = Color(0xFFC084FC),
        foilAccent = Color(0xFFF9A8D4),
        amoledFactor = 0f
    )

    // 6. MATCHA ("Kyoto Moss & Gold") — Ancient cedar-moss, ceremonial matcha-jade & kintsugi gold
    val Matcha = ReaderPalette(
        id = ReaderThemeId.MATCHA,
        label = R.string.palette_matcha_name,
        tagline = R.string.palette_matcha_description,
        isDark = true,
        bg = Color(0xFF0C1712),
        surface = Color(0xFF14241D),
        surfaceAlt = Color(0xFF1D3329),
        border = Color(0xFF315243),
        text = Color(0xFFF4FAF5),
        textMuted = Color(0xFFA9C4B4),
        accent = Color(0xFF52D68A),
        accentFg = Color(0xFF06150C),
        accentSecondary = Color(0xFFF4C95D),
        playbackAccent = Color(0xFF65DF99),
        highlightBg = Color(0xFF1B3F2D),
        highlightFg = Color(0xFFF4FAF5),
        readerBg = Color(0xFF0E1B15),
        readerFg = Color(0xFFF4FAF5),
        badgeOkBg = Color(0xFF173828),
        badgeOkFg = Color(0xFF86EFAC),
        badgeWarnBg = Color(0xFF3B2E12),
        badgeWarnFg = Color(0xFFFDE68A),
        glassSurface = Color(0xCC14251D),
        glassBorder = Color(0x45F4C95D),
        auroraSecondary = Color(0xFFF4C95D),
        auroraTertiary = Color(0xFF34D399),
        foilAccent = Color(0xFFFDE68A),
        amoledFactor = 0f
    )

    // 7. NORDIC ("Nordic Glacier" — Creative Daylight) — Frosted arctic mist, cerulean, deep fjord-teal & bronze
    val Nordic = ReaderPalette(
        id = ReaderThemeId.NORDIC,
        label = R.string.palette_nordic_name,
        tagline = R.string.palette_nordic_description,
        isDark = false,
        bg = Color(0xFFECF3F9),
        surface = Color(0xFFF8FBFF),
        surfaceAlt = Color(0xFFDCEAF5),
        border = Color(0xFFBBD0E2),
        text = Color(0xFF0F1D2D),
        textMuted = Color(0xFF455B73),
        accent = Color(0xFF03669C),
        accentFg = Color(0xFFFFFFFF),
        accentSecondary = Color(0xFF0B6B63),
        playbackAccent = Color(0xFF075985),
        highlightBg = Color(0xFFC4E5FA),
        highlightFg = Color(0xFF082036),
        readerBg = Color(0xFFF7FBFF),
        readerFg = Color(0xFF0F1D2D),
        badgeOkBg = Color(0xFFD1FAE5),
        badgeOkFg = Color(0xFF065F46),
        badgeWarnBg = Color(0xFFFEF3C7),
        badgeWarnFg = Color(0xFF92400E),
        glassSurface = Color(0xE8F6FBFF),
        glassBorder = Color(0x420284C7),
        auroraSecondary = Color(0xFF0D9488),
        auroraTertiary = Color(0xFF0284C7),
        foilAccent = Color(0xFF734E14),
        amoledFactor = 0f
    )

    // 8. SEPIA ("Illuminated Vellum" — Warm Daylight) — Gilded parchment, amber-sienna & burnished antique gold-bronze
    val Sepia = ReaderPalette(
        id = ReaderThemeId.SEPIA,
        label = R.string.palette_sepia_name,
        tagline = R.string.palette_sepia_description,
        isDark = false,
        bg = Color(0xFFF4EAD5),
        surface = Color(0xFFFCF6E8),
        surfaceAlt = Color(0xFFE9DCC2),
        border = Color(0xFFCBB894),
        text = Color(0xFF241A10),
        textMuted = Color(0xFF65503A),
        accent = Color(0xFF9A4409),
        accentFg = Color(0xFFFFFFFF),
        accentSecondary = Color(0xFF7C4A0E),
        playbackAccent = Color(0xFF8F3F08),
        highlightBg = Color(0xFFF1CF94),
        highlightFg = Color(0xFF221509),
        readerBg = Color(0xFFFAF3E3),
        readerFg = Color(0xFF241A10),
        badgeOkBg = Color(0xFFDCEAD4),
        badgeOkFg = Color(0xFF214D24),
        badgeWarnBg = Color(0xFFF3DAB0),
        badgeWarnFg = Color(0xFF78450F),
        glassSurface = Color(0xE8FBF3E4),
        glassBorder = Color(0x469A4409),
        auroraSecondary = Color(0xFFD97706),
        auroraTertiary = Color(0xFFB45309),
        foilAccent = Color(0xFF6E470B),
        amoledFactor = 0f
    )

    // 9. LIGHT ("Warm Editorial")
    val Light = ReaderPalette(
        id = ReaderThemeId.LIGHT,
        label = R.string.palette_light_name,
        tagline = R.string.palette_light_description,
        isDark = false,
        bg = WarmEditorial.background,
        primary = WarmEditorial.primary,
        progressAccent = WarmEditorial.accent,
        surface = WarmEditorial.surface,
        surfaceAlt = Color(0xFFF3E9DE),
        border = Color(0xFFC4AC9C),
        text = WarmEditorial.textPrimary,
        textMuted = Color(0xFF58453D),
        accent = Color(0xFF785040),
        accentFg = WarmEditorial.background,
        accentSecondary = Color(0xFF694234),
        playbackAccent = Color(0xFF70402E),
        highlightBg = Color(0xFFF2DFD4),
        highlightFg = WarmEditorial.textPrimary,
        readerBg = WarmEditorial.background,
        readerFg = WarmEditorial.textPrimary,
        badgeOkBg = Color(0xFFDCFCE7),
        badgeOkFg = Color(0xFF166534),
        badgeWarnBg = Color(0xFFFEF3C7),
        badgeWarnFg = Color(0xFF77370C),
        glassSurface = Color(0xEBE8D8C8),
        glassBorder = Color(0x52805747),
        auroraSecondary = WarmEditorial.accent,
        auroraTertiary = Color(0xFFD9AA85),
        foilAccent = Color(0xFF734029),
        amoledFactor = 0f
    )

    fun forId(id: ReaderThemeId): ReaderPalette = when (id) {
        ReaderThemeId.DARK -> Dark
        ReaderThemeId.AMOLED -> Amoled
        ReaderThemeId.ABYSS -> Abyss
        ReaderThemeId.SOLARIS -> Solaris
        ReaderThemeId.SAKURA -> Sakura
        ReaderThemeId.MATCHA -> Matcha
        ReaderThemeId.NORDIC -> Nordic
        ReaderThemeId.SEPIA -> Sepia
        ReaderThemeId.LIGHT -> Light
    }

    val all: List<ReaderPalette> = listOf(
        Dark,
        Amoled,
        Abyss,
        Solaris,
        Sakura,
        Matcha,
        Nordic,
        Sepia,
        Light
    )

    fun nextPaletteId(current: ReaderThemeId): ReaderThemeId {
        val idx = all.indexOfFirst { it.id == current }
        return if (idx < 0) Dark.id else all[(idx + 1) % all.size].id
    }

    /**
     * Pure-Kotlin optical palette interpolation between two ReaderPalettes.
     * Smoothly blends all 23 color slots and `amoledFactor` for zero-cut theme transitions.
     */
    fun lerpPalette(start: ReaderPalette, stop: ReaderPalette, fraction: Float): ReaderPalette {
        val t = if (fraction.isFinite()) fraction.coerceIn(0f, 1f) else 1f
        val activeMeta = if (t < 0.5f) start else stop
        return ReaderPalette(
            id = activeMeta.id,
            label = activeMeta.label,
            tagline = activeMeta.tagline,
            isDark = activeMeta.isDark,
            bg = lerp(start.bg, stop.bg, t),
            surface = lerp(start.surface, stop.surface, t),
            surfaceAlt = lerp(start.surfaceAlt, stop.surfaceAlt, t),
            border = lerp(start.border, stop.border, t),
            text = lerp(start.text, stop.text, t),
            textMuted = lerp(start.textMuted, stop.textMuted, t),
            primary = lerp(start.primary, stop.primary, t),
            progressAccent = lerp(start.progressAccent, stop.progressAccent, t),
            accent = lerp(start.accent, stop.accent, t),
            accentFg = lerp(start.accentFg, stop.accentFg, t),
            accentSecondary = lerp(start.accentSecondary, stop.accentSecondary, t),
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
            auroraTertiary = lerp(start.auroraTertiary, stop.auroraTertiary, t),
            foilAccent = lerp(start.foilAccent, stop.foilAccent, t),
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

val LocalReaderPalette = staticCompositionLocalOf { ReaderPalettes.Light }

/**
 * Spring-driven optical palette morphing across all 23 color slots + `amoledFactor`.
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
    val primary by animateColorAsState(target.primary, colorSpec, label = "palette_primary")
    val progressAccent by animateColorAsState(target.progressAccent, colorSpec, label = "palette_progress")
    val accent by animateColorAsState(target.accent, colorSpec, label = "palette_accent")
    val accentFg by animateColorAsState(target.accentFg, colorSpec, label = "palette_accentFg")
    val accentSecondary by animateColorAsState(target.accentSecondary, colorSpec, label = "palette_accentSecondary")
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
    val auroraTertiary by animateColorAsState(target.auroraTertiary, colorSpec, label = "palette_auroraTertiary")
    val foilAccent by animateColorAsState(target.foilAccent, colorSpec, label = "palette_foilAccent")
    val amoledFactor by animateFloatAsState(target.amoledFactor, floatSpec, label = "palette_amoledFactor")

    return ReaderPalette(
        id = target.id,
        label = target.label,
        tagline = target.tagline,
        isDark = target.isDark,
        bg = bg,
        surface = surface,
        surfaceAlt = surfaceAlt,
        border = border,
        text = text,
        textMuted = textMuted,
        primary = primary,
        progressAccent = progressAccent,
        accent = accent,
        accentFg = accentFg,
        accentSecondary = accentSecondary,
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
        auroraTertiary = auroraTertiary,
        foilAccent = foilAccent,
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
            primary = palette.primary,
            onPrimary = palette.accentFg,
            secondary = palette.playbackAccent,
            onSecondary = palette.accentFg,
            tertiary = palette.accentSecondary,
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
            primary = palette.primary,
            onPrimary = palette.accentFg,
            secondary = palette.playbackAccent,
            onSecondary = palette.accentFg,
            tertiary = palette.accentSecondary,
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
        MaterialTheme(colorScheme = colorScheme) {
            // Scale custom labels with their font size. Keep Material typography in sp so
            // floating text fields can interpolate between their expanded and collapsed styles.
            ProvideTextStyle(TextStyle(lineHeight = 1.32.em), content = content)
        }
    }
}
