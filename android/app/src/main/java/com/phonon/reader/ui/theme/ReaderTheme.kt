package com.phonon.reader.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import com.phonon.reader.model.ReaderThemeId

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
    val badgeWarnFg: Color
)

object ReaderPalettes {
    val Dark = ReaderPalette(
        id = ReaderThemeId.DARK,
        label = "Obsidian",
        isDark = true,
        bg = Color(0xFF0E1617),
        surface = Color(0xFF172223),
        surfaceAlt = Color(0xFF223031),
        border = Color(0xFF354446),
        text = Color(0xFFF8FAFC),
        textMuted = Color(0xFFA8B9BB),
        accent = Color(0xFF85E5CA),
        accentFg = Color(0xFF0E1617),
        playbackAccent = Color(0xFF85E5CA),
        highlightBg = Color(0xFF224840),
        highlightFg = Color(0xFFF8FAFC),
        readerBg = Color(0xFF0E1617),
        readerFg = Color(0xFFF8FAFC),
        badgeOkBg = Color(0xFF142938),
        badgeOkFg = Color(0xFF7DD3FC),
        badgeWarnBg = Color(0xFF3C2A12),
        badgeWarnFg = Color(0xFFFCD34D)
    )

    val Amoled = Dark.copy(
        id = ReaderThemeId.AMOLED,
        label = "AMOLED",
        bg = Color(0xFF000000),
        surface = Color(0xFF0C0F14),
        surfaceAlt = Color(0xFF141922),
        border = Color(0xFF1F2633),
        readerBg = Color(0xFF000000)
    )

    val Light = ReaderPalette(
        id = ReaderThemeId.LIGHT,
        label = "Light",
        isDark = false,
        bg = Color(0xFFF5F6F1),
        surface = Color(0xFFFFFFFF),
        surfaceAlt = Color(0xFFE5EDE9),
        border = Color(0xFFD5DCE6),
        text = Color(0xFF18202C),
        textMuted = Color(0xFF5C687A),
        accent = Color(0xFF086853),
        accentFg = Color(0xFFFFFFFF),
        playbackAccent = Color(0xFF086853),
        highlightBg = Color(0xFFCBEFDE),
        highlightFg = Color(0xFF103F35),
        readerBg = Color(0xFFFFFFFF),
        readerFg = Color(0xFF1E293B),
        badgeOkBg = Color(0xFFDCFCE7),
        badgeOkFg = Color(0xFF166534),
        badgeWarnBg = Color(0xFFFEF3C7),
        badgeWarnFg = Color(0xFF92400E)
    )

    val Sepia = ReaderPalette(
        id = ReaderThemeId.SEPIA,
        label = "Sepia",
        isDark = false,
        bg = Color(0xFFEDE3D1),
        surface = Color(0xFFF7EFE0),
        surfaceAlt = Color(0xFFE5D9C3),
        border = Color(0xFFCFC0A3),
        text = Color(0xFF382C20),
        textMuted = Color(0xFF705E4B),
        accent = Color(0xFFA35229),
        accentFg = Color(0xFFFFFFFF),
        playbackAccent = Color(0xFFA35229),
        highlightBg = Color(0xFFF1D29B),
        highlightFg = Color(0xFF261A0E),
        readerBg = Color(0xFFFAF4E8),
        readerFg = Color(0xFF34281C),
        badgeOkBg = Color(0xFFDAE8D3),
        badgeOkFg = Color(0xFF245027),
        badgeWarnBg = Color(0xFFF3DCB0),
        badgeWarnFg = Color(0xFF7A4813)
    )

    fun forId(id: ReaderThemeId): ReaderPalette = when (id) {
        ReaderThemeId.DARK -> Dark
        ReaderThemeId.AMOLED -> Amoled
        ReaderThemeId.LIGHT -> Light
        ReaderThemeId.SEPIA -> Sepia
    }

    val all: List<ReaderPalette> = listOf(Dark, Amoled, Light, Sepia)
}

val LocalReaderPalette = staticCompositionLocalOf { ReaderPalettes.Dark }

@Composable
fun PhononReaderTheme(
    themeId: ReaderThemeId,
    content: @Composable () -> Unit
) {
    val palette = ReaderPalettes.forId(themeId)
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

    CompositionLocalProvider(LocalReaderPalette provides palette) {
        MaterialTheme(
            colorScheme = colorScheme,
            content = content
        )
    }
}
