package com.phonon.reader.ui.adaptive

import androidx.window.core.layout.WindowHeightSizeClass
import androidx.window.core.layout.WindowSizeClass
import org.junit.Assert.assertEquals
import org.junit.Test

class ReaderWindowSizeTest {
    @Test
    fun widthBucketsStartAtTheirInclusiveLowerBounds() {
        val cases = listOf(
            0f to ReaderWindowWidth.CompactSmall,
            359.99f to ReaderWindowWidth.CompactSmall,
            360f to ReaderWindowWidth.CompactMedium,
            411.99f to ReaderWindowWidth.CompactMedium,
            412f to ReaderWindowWidth.CompactLarge,
            599.99f to ReaderWindowWidth.CompactLarge,
            600f to ReaderWindowWidth.Medium,
            839.99f to ReaderWindowWidth.Medium,
            840f to ReaderWindowWidth.Expanded,
            1600f to ReaderWindowWidth.Expanded
        )

        for ((widthDp, expected) in cases) {
            val windowSizeClass = WindowSizeClass.compute(widthDp, 600f)
            assertEquals("Width at ${widthDp}dp", expected, resolveReaderWindowSize(windowSizeClass, widthDp).width)
        }
    }

    @Test
    fun heightUsesMaterialBreakpointsIndependentlyOfWidth() {
        val cases = listOf(
            479.99f to WindowHeightSizeClass.COMPACT,
            480f to WindowHeightSizeClass.MEDIUM,
            899.99f to WindowHeightSizeClass.MEDIUM,
            900f to WindowHeightSizeClass.EXPANDED
        )

        for (widthDp in listOf(359f, 360f, 412f, 600f, 840f)) {
            for ((heightDp, expected) in cases) {
                val windowSizeClass = WindowSizeClass.compute(widthDp, heightDp)
                assertEquals(
                    "Height at ${widthDp}dp × ${heightDp}dp",
                    expected,
                    resolveReaderWindowSize(windowSizeClass, widthDp).height
                )
            }
        }
    }
}
