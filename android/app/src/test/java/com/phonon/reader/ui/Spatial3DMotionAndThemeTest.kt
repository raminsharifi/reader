package com.phonon.reader.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.lerp
import com.phonon.reader.model.BlockKind
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.LibraryStorePayload
import com.phonon.reader.model.ParagraphBlock
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.model.ReaderThemeId
import com.phonon.reader.model.SpeechChunk
import com.phonon.reader.ui.motion.GenerativeCoverMotif
import com.phonon.reader.ui.motion.Spatial3DMath
import com.phonon.reader.ui.motion.resolveGenerativeCoverSurfaceColors
import com.phonon.reader.ui.motion.resolveGenerativeEditionColors
import com.phonon.reader.ui.screens.findOpeningDropCapParagraphIndex
import com.phonon.reader.ui.screens.isDropCapMedallionActive
import com.phonon.reader.ui.screens.renderDropCapAwareChunkText
import com.phonon.reader.ui.screens.resolveParagraphDropCapLetter
import com.phonon.reader.ui.shaders.PhononShaders
import com.phonon.reader.ui.shaders.ShaderClockMode
import com.phonon.reader.ui.shaders.ShaderTimeSource
import com.phonon.reader.ui.shaders.resolveAdaptiveClockMode
import com.phonon.reader.ui.shaders.resolveReducedMotionScale
import com.phonon.reader.ui.theme.ReaderPalettes
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.hypot

class Spatial3DMotionAndThemeTest {
    @Test
    fun warmEditorialUsesTheSameReadingAndChromeColors() {
        assertEquals(ReaderThemeId.LIGHT, ReaderPreferences().theme)
        assertEquals(ReaderThemeId.LIGHT, ReaderThemeId.fromWireName(null))
        assertEquals(ReaderThemeId.DARK, ReaderThemeId.fromWireName("dark"))
        val light = ReaderPalettes.forId(ReaderThemeId.LIGHT)
        assertEquals(Color(0xFFFAF6F0), light.bg)
        assertEquals(Color(0xFFE8D8C8), light.surface)
        assertEquals(Color(0xFF805747), light.primary)
        assertEquals(Color(0xFFC17C60), light.progressAccent)
        assertEquals(Color(0xFF282321), light.text)
        assertEquals(light.bg, light.readerBg)
        assertEquals(light.text, light.readerFg)
        assertTrue(ReaderPalettes.contrastRatio(light.primary, light.accentFg) >= 4.5f)
    }


    @Test
    fun tiltVectorClampsMagnitudePreservesDirectionAndSanitizesNaN() {
        val inside = Spatial3DMath.clampTiltVector(0.3f, -0.4f, maxMagnitude = 1f)
        assertEquals(0.3f, inside.x, 1e-4f)
        assertEquals(-0.4f, inside.y, 1e-4f)

        val outside = Spatial3DMath.clampTiltVector(3f, 4f, maxMagnitude = 1f)
        assertEquals(1f, hypot(outside.x, outside.y), 1e-4f)
        assertEquals(0.6f, outside.x, 1e-4f)
        assertEquals(0.8f, outside.y, 1e-4f)

        val invalid = Spatial3DMath.clampTiltVector(Float.NaN, Float.POSITIVE_INFINITY, maxMagnitude = 1f)
        assertEquals(0f, invalid.x, 1e-5f)
        assertEquals(0f, invalid.y, 1e-5f)
    }

    @Test
    fun springSolverConvergesSmoothlyAt120FpsWithoutInstability() {
        var pos = 0f
        var vel = 0f
        val dt120Hz = 1f / 120f
        repeat(240) {
            val step = Spatial3DMath.stepSpring(
                position = pos,
                velocity = vel,
                target = 1f,
                stiffness = 260f,
                dampingRatio = 0.82f,
                dtSeconds = dt120Hz
            )
            pos = step.position
            vel = step.velocity
            assertTrue("Spring position must stay bounded", pos in -0.25f..1.35f)
        }
        assertEquals(1f, pos, 1e-3f)
        assertEquals(0f, vel, 1e-2f)
    }

    @Test
    fun pageTurnPerspectiveAvoidsNinetyDegreeSingularityAndDecidesSnaps() {
        val extremeLeft = Spatial3DMath.computePageTurnTransform(-4.5f, reducedMotion = false)
        assertEquals(-1f, extremeLeft.clampedProgress, 1e-4f)
        assertTrue(abs(extremeLeft.rotationYDeg) <= 84f)
        assertTrue(extremeLeft.spineCreaseAlpha in 0f..1f)
        assertTrue(extremeLeft.castShadowAlpha in 0f..1f)
        assertTrue(extremeLeft.isForwardCurl)

        val rest = Spatial3DMath.computePageTurnTransform(0f, reducedMotion = false)
        assertEquals(0f, rest.rotationYDeg, 1e-4f)
        assertEquals(0f, rest.spineCreaseAlpha, 1e-4f)

        // Swipe left past distance threshold -> +1 (next section)
        assertEquals(1, Spatial3DMath.shouldCompletePageTurn(-0.30f, 0f, 1080f))
        // Fast left flick with modest drag -> +1 (next section)
        assertEquals(1, Spatial3DMath.shouldCompletePageTurn(-0.09f, -1500f, 1080f))
        // Swipe right past distance threshold -> -1 (previous section)
        assertEquals(-1, Spatial3DMath.shouldCompletePageTurn(0.28f, 0f, 1080f))
        // Small drag & slow release -> 0 (snap back)
        assertEquals(0, Spatial3DMath.shouldCompletePageTurn(-0.11f, -200f, 1080f))
    }

    @Test
    fun dualLeafPageTurnDifferentiatesForwardCurlAndBackwardReturnOptics() {
        val midForward = Spatial3DMath.computePageTurnTransform(-0.50f, reducedMotion = false)
        assertTrue(midForward.isForwardCurl)
        assertTrue(midForward.rotationYDeg < -35f)
        assertTrue(midForward.foldSpecularAlpha > 0.5f)
        assertTrue(midForward.reversePaperStripWidthFactor > 0.10f)
        assertTrue(midForward.foreEdgeStackReveal > 0.7f)

        val midBackward = Spatial3DMath.computePageTurnTransform(0.50f, reducedMotion = false)
        assertFalse(midBackward.isForwardCurl)
        // Incoming previous leaf swings from -82 deg at p=0 toward 0 deg at p=1
        assertTrue(midBackward.rotationYDeg in -50f..-30f)
        assertTrue(midBackward.foldSpecularAlpha > 0.5f)
        assertTrue(midBackward.reversePaperStripWidthFactor > 0.10f)

        val finishedBackward = Spatial3DMath.computePageTurnTransform(1.0f, reducedMotion = false)
        assertEquals(0f, finishedBackward.rotationYDeg, 1e-3f)
    }

    @Test
    fun coverFlowAndVaultScrollProjectSymmetric3DPerspectiveAndFocalBoost() {
        val center = Spatial3DMath.computeCoverFlowTransform(
            itemCenterPx = 540f,
            viewportCenterPx = 540f,
            viewportSpanPx = 1080f,
            reducedMotion = false
        )
        assertEquals(0f, center.rotationYDeg, 1e-4f)
        assertEquals(1f, center.scale, 1e-4f)
        assertEquals(1f, center.alpha, 1e-4f)
        assertEquals(1f, center.focalElevation, 1e-4f)
        assertTrue(center.focalSheenBoost > 0.15f)

        val leftCard = Spatial3DMath.computeCoverFlowTransform(180f, 540f, 1080f, reducedMotion = false)
        val rightCard = Spatial3DMath.computeCoverFlowTransform(900f, 540f, 1080f, reducedMotion = false)
        assertTrue("Left cover-flow card tilts inward positively", leftCard.rotationYDeg > 15f)
        assertEquals(-leftCard.rotationYDeg, rightCard.rotationYDeg, 1e-4f)
        assertEquals(leftCard.scale, rightCard.scale, 1e-4f)
        assertTrue(leftCard.scale in 0.82f..0.99f)
        assertEquals(0f, leftCard.focalElevation, 1e-4f)

        val topEdgeVault = Spatial3DMath.computeVaultScrollTransform(40f, 2000f, reducedMotion = false)
        val midVault = Spatial3DMath.computeVaultScrollTransform(1000f, 2000f, reducedMotion = false)
        assertEquals(0f, midVault.rotationXDeg, 1e-4f)
        assertTrue(topEdgeVault.rotationXDeg > 0f)
        assertTrue(topEdgeVault.scale < 1f)
    }

    @Test
    fun portalTransitionAndSwingingCoverLeafCrossNinetyDegreesCleanly() {
        val libraryState = Spatial3DMath.computePortalTransitionTransform(0f, reducedMotion = false)
        assertEquals(1f, libraryState.libraryScale, 1e-4f)
        assertEquals(1f, libraryState.libraryAlpha, 1e-4f)
        assertEquals(0f, libraryState.readerAlpha, 1e-4f)
        assertTrue(libraryState.readerRotationYDeg > 40f)

        val readerState = Spatial3DMath.computePortalTransitionTransform(1f, reducedMotion = false)
        assertEquals(1f, readerState.readerScale, 1e-4f)
        assertEquals(0f, readerState.readerRotationYDeg, 1e-4f)
        assertEquals(1f, readerState.readerAlpha, 1e-4f)
        assertEquals(0f, readerState.libraryAlpha, 1e-4f)

        // Underdamped spring overshoot > 1f must never produce out-of-range [0, 1] alpha
        val overshoot = Spatial3DMath.computePortalTransitionTransform(1.07f, reducedMotion = false)
        assertTrue(overshoot.libraryAlpha in 0f..1f)
        assertTrue(overshoot.readerAlpha in 0f..1f)
        assertTrue(overshoot.scrimAlpha in 0f..1f)

        // 3D Swinging Hardcover Front-Board & Ivory Flyleaf Portal Math (0 deg -> -115 deg)
        val closedCover = Spatial3DMath.computePortalCoverSwing(0f, reducedMotion = false)
        assertEquals(0f, closedCover.coverRotationYDeg, 1e-4f)
        assertFalse(closedCover.isShowingFlyleaf)

        val midExterior = Spatial3DMath.computePortalCoverSwing(0.50f, reducedMotion = false)
        assertEquals(-57.5f, midExterior.coverRotationYDeg, 1e-3f)
        assertFalse(midExterior.isShowingFlyleaf)
        assertEquals(1f, midExterior.boardAlpha, 1e-3f)
        assertTrue(midExterior.fannedPagesSpread > 0.95f)

        // Exact -90 deg silhouette crossing avoids -90.0 deg singularity
        val silhouetteCrossing = Spatial3DMath.computePortalCoverSwing(90f / 115f, reducedMotion = false)
        assertTrue(abs(silhouetteCrossing.coverRotationYDeg + 90f) >= 0.45f)

        // Past -90 deg switches cleanly to interior ivory flyleaf with spine shadow
        val flyleafPhase = Spatial3DMath.computePortalCoverSwing(0.86f, reducedMotion = false)
        assertTrue(flyleafPhase.coverRotationYDeg < -95f)
        assertTrue(flyleafPhase.isShowingFlyleaf)
        assertTrue(flyleafPhase.flyleafSpineShadowAlpha > 0.30f)

        val fullyOpen = Spatial3DMath.computePortalCoverSwing(1.0f, reducedMotion = false)
        assertEquals(-115f, fullyOpen.coverRotationYDeg, 1e-3f)
        assertEquals(0f, fullyOpen.boardAlpha, 1e-3f)
    }

    @Test
    fun speechProsodyEnvelopeSynthesizesLivingCadenceAttackAnd600msRingDown() {
        var minSample = 1f
        var maxSample = 0f
        for (frame in 0..120) {
            val t = frame / 60f
            val e = Spatial3DMath.computeProsodyEnergy(
                timeSeconds = t,
                isSpeaking = true,
                timeSinceSpeakStartSeconds = 1.5f,
                speed = 1.15f
            )
            assertTrue("Prosody energy must remain in [0, 1]", e in 0f..1f)
            if (e < minSample) minSample = e
            if (e > maxSample) maxSample = e
        }
        assertTrue("Living prosody must modulate dynamically across syllables", (maxSample - minSample) > 0.30f)

        // Smooth onset attack on play
        val onsetStart = Spatial3DMath.computeProsodyEnergy(
            timeSeconds = 0.08f,
            isSpeaking = true,
            timeSinceSpeakStartSeconds = 0f
        )
        val onsetFull = Spatial3DMath.computeProsodyEnergy(
            timeSeconds = 0.08f,
            isSpeaking = true,
            timeSinceSpeakStartSeconds = 0.45f
        )
        assertTrue("Vocal onset should ramp smoothly from floor", onsetFull > onsetStart)

        // 600ms post-pause acoustic ring-down decay
        val pauseStart = Spatial3DMath.computeProsodyEnergy(
            timeSeconds = 2.0f,
            isSpeaking = false,
            timeSincePauseSeconds = 0.02f
        )
        val pauseMid = Spatial3DMath.computeProsodyEnergy(
            timeSeconds = 2.25f,
            isSpeaking = false,
            timeSincePauseSeconds = 0.28f
        )
        val pauseSettled = Spatial3DMath.computeProsodyEnergy(
            timeSeconds = 2.70f,
            isSpeaking = false,
            timeSincePauseSeconds = 0.65f
        )
        assertTrue(pauseStart > pauseMid)
        assertTrue(pauseMid > pauseSettled)
        assertEquals(0.08f, pauseSettled, 1e-4f)
    }

    @Test
    fun hitPointCornerTorqueDepressesTouchedCornersAndEdgesIntoZSpace() {
        // Touching top-left (nx = -1, ny = -1) -> top & left edges depress into +Z (rotX > 0, rotY < 0)
        val topLeft = Spatial3DMath.computeCornerTorque(
            hitNormalizedX = -1f,
            hitNormalizedY = -1f,
            pressProgress = 1f,
            maxPitchXDeg = 9f,
            maxRollYDeg = 11f,
            pressedScale = 0.94f
        )
        assertTrue(topLeft.rotationXDeg > 7f)
        assertTrue(topLeft.rotationYDeg < -9f)
        assertEquals(0.94f, topLeft.scale, 1e-4f)

        // Touching right edge (nx = +1, ny = 0) -> right edge tips down into +Z (rotY > 0, rotX == 0)
        val rightEdge = Spatial3DMath.computeCornerTorque(
            hitNormalizedX = 1f,
            hitNormalizedY = 0f,
            pressProgress = 1f,
            maxPitchXDeg = 9f,
            maxRollYDeg = 11f
        )
        assertEquals(0f, rightEdge.rotationXDeg, 1e-4f)
        assertTrue(rightEdge.rotationYDeg > 9f)

        // Reduced motion suppresses 3D torque rotations while preserving tactile scale cue
        val reduced = Spatial3DMath.computeCornerTorque(-1f, -1f, 1f, reducedMotion = true)
        assertEquals(0f, reduced.rotationXDeg, 1e-5f)
        assertEquals(0f, reduced.rotationYDeg, 1e-5f)
    }

    @Test
    fun dynamicHardcoverGeometryPlinthShadowAndManuscriptStatsSatisfyPhysicalInvariants() {
        val tiltedLeft = Spatial3DMath.computeHardcoverGeometry(tiltX = -0.9f, tiltY = -0.4f)
        val tiltedRight = Spatial3DMath.computeHardcoverGeometry(tiltX = 0.9f, tiltY = 0.4f)
        assertTrue("Tilting left widens fore-edge paper block", tiltedLeft.foreEdgeWidthFactor > 1.5f)
        assertTrue("Tilting right foreshortens fore-edge", tiltedRight.foreEdgeWidthFactor < 0.4f)
        assertTrue("Tilting right rolls cloth spine cylinder into view", tiltedRight.spineWrapWidthFactor > tiltedLeft.spineWrapWidthFactor)
        assertTrue("Tilting right reveals woven headband caps", tiltedRight.headbandRevealFactor > 0.8f)

        val parallax = Spatial3DMath.computeCoverPlaneParallax(tiltX = 0.8f, tiltY = -0.6f)
        assertTrue(parallax.backgroundOffsetXFactor < 0f)
        assertTrue(parallax.foilFrameOffsetXFactor > 0f)
        assertTrue(parallax.titlePlateOffsetXFactor > parallax.foilFrameOffsetXFactor)

        // Inverse-breathing levitation shadow: highest book apex (sin = -1) vs lowest hover (sin = +1)
        val tApex = (1.5f * PI.toFloat()) / 1.65f   // sin(t * 1.65) = -1 (highest altitude)
        val tHover = (0.5f * PI.toFloat()) / 1.65f  // sin(t * 1.65) = +1 (closest to glass plinth)
        val apexShadow = Spatial3DMath.computePlinthLevitationShadow(tApex, reducedMotion = false)
        val hoverShadow = Spatial3DMath.computePlinthLevitationShadow(tHover, reducedMotion = false)
        assertTrue(hoverShadow.shadowAlphaFactor > apexShadow.shadowAlphaFactor)
        assertTrue(hoverShadow.shadowScaleFactor > apexShadow.shadowScaleFactor)

        val emptyStats = Spatial3DMath.estimateManuscriptStats("   ")
        assertEquals(0, emptyStats.wordCount)
        assertEquals(0, emptyStats.estimatedMinutes)

        val sampleText = List(320) { "phonon" }.joinToString(" ")
        val stats = Spatial3DMath.estimateManuscriptStats(sampleText, wordsPerMinute = 160)
        assertEquals(320, stats.wordCount)
        assertEquals(2, stats.estimatedMinutes)
    }

    @Test
    fun reducedMotionZeroesRotationsAndScalesSystemDuration() {
        assertEquals(0f, resolveReducedMotionScale(0f), 1e-5f)
        assertEquals(0f, resolveReducedMotionScale(-1f), 1e-5f)
        assertEquals(0f, resolveReducedMotionScale(Float.NaN), 1e-5f)
        assertEquals(1f, resolveReducedMotionScale(1f), 1e-5f)

        val cfReduced = Spatial3DMath.computeCoverFlowTransform(150f, 540f, 1080f, reducedMotion = true)
        assertEquals(0f, cfReduced.rotationYDeg, 1e-5f)
        assertEquals(0f, cfReduced.rotationXDeg, 1e-5f)

        val pageReduced = Spatial3DMath.computePageTurnTransform(-0.6f, reducedMotion = true)
        assertEquals(0f, pageReduced.rotationYDeg, 1e-5f)

        val portalReduced = Spatial3DMath.computePortalTransitionTransform(0.5f, reducedMotion = true)
        assertEquals(0f, portalReduced.readerRotationYDeg, 1e-5f)
        assertEquals(0f, portalReduced.libraryRotationYDeg, 1e-5f)

        val swingReduced = Spatial3DMath.computePortalCoverSwing(0.5f, reducedMotion = true)
        assertEquals(0f, swingReduced.boardAlpha, 1e-5f)

        val clock = ShaderTimeSource(7199.5f)
        clock.advance(1.0f)
        assertEquals(0.5f, clock.timeSeconds(), 1e-3f)
    }

    @Test
    fun speedDialQuantizesOntoFiveHundredthDetents() {
        assertEquals(0.50f, Spatial3DMath.quantizeSpeedDetent(0.12f), 1e-4f)
        assertEquals(2.00f, Spatial3DMath.quantizeSpeedDetent(2.75f), 1e-4f)
        assertEquals(1.25f, Spatial3DMath.quantizeSpeedDetent(1.262f), 1e-4f)
        assertEquals(1.35f, Spatial3DMath.quantizeSpeedDetent(1.338f), 1e-4f)
        assertEquals(1.00f, Spatial3DMath.quantizeSpeedDetent(Float.NaN), 1e-4f)
        assertEquals(0.5f, Spatial3DMath.speedToNormalizedFraction(1.25f), 1e-4f)
    }

    @Test
    fun themePalettesOpticalMorphingAndAllFourAgslShadersSatisfyInvariants() {
        assertEquals(9, ReaderPalettes.all.size)
        assertEquals(ReaderThemeId.entries.toSet(), ReaderPalettes.all.map { it.id }.toSet())
        assertTrue(
            ReaderPalettes.Dark.isDark &&
                ReaderPalettes.Amoled.isDark &&
                ReaderPalettes.Abyss.isDark &&
                ReaderPalettes.Solaris.isDark &&
                ReaderPalettes.Sakura.isDark &&
                ReaderPalettes.Matcha.isDark
        )
        assertTrue(
            !ReaderPalettes.Nordic.isDark &&
                !ReaderPalettes.Sepia.isDark &&
                !ReaderPalettes.Light.isDark
        )
        assertEquals(0f, ReaderPalettes.Dark.amoledFactor, 1e-5f)
        assertEquals(1f, ReaderPalettes.Amoled.amoledFactor, 1e-5f)

        // Verify nextPaletteId cycles cleanly across all 9 unique palettes
        val visited = mutableSetOf<ReaderThemeId>()
        var cursor = ReaderThemeId.DARK
        repeat(9) {
            visited.add(cursor)
            cursor = ReaderPalettes.nextPaletteId(cursor)
        }
        assertEquals(9, visited.size)
        assertEquals(ReaderThemeId.DARK, cursor)

        for (p in ReaderPalettes.all) {
            val bodyContrast = ReaderPalettes.contrastRatio(p.readerFg, p.readerBg)
            val uiContrast = ReaderPalettes.contrastRatio(p.text, p.bg)
            val highlightContrast = ReaderPalettes.contrastRatio(p.highlightFg, p.highlightBg)
            val accentButtonContrast = ReaderPalettes.contrastRatio(p.accentFg, p.primary)
            val playbackButtonContrast = ReaderPalettes.contrastRatio(p.accentFg, p.playbackFill)

            assertTrue("${p.label} reader body contrast ($bodyContrast) < 7.0", bodyContrast >= 7.0f)
            assertTrue("${p.label} UI text contrast ($uiContrast) < 7.0", uiContrast >= 7.0f)
            assertTrue("${p.label} sentence highlight contrast ($highlightContrast) < 4.5", highlightContrast >= 4.5f)
            assertTrue("${p.label} accent button contrast ($accentButtonContrast) < 4.5", accentButtonContrast >= 4.5f)
            assertTrue("${p.label} playback button contrast ($playbackButtonContrast) < 4.5", playbackButtonContrast >= 4.5f)
            assertTrue("${p.id} must reference a name and tagline", p.label != 0 && p.tagline != 0)

            // WCAG AA (>= 4.6:1, strictly exceeding 4.5:1) matrix for foilAccent & accentSecondary across bg, surface, surfaceAlt
            val foilVsBg = ReaderPalettes.contrastRatio(p.foilAccent, p.bg)
            val foilVsSurface = ReaderPalettes.contrastRatio(p.foilAccent, p.surface)
            val foilVsSurfaceAlt = ReaderPalettes.contrastRatio(p.foilAccent, p.surfaceAlt)
            assertTrue("${p.label} foilAccent vs bg ($foilVsBg) < 4.6", foilVsBg >= 4.6f)
            assertTrue("${p.label} foilAccent vs surface ($foilVsSurface) < 4.6", foilVsSurface >= 4.6f)
            assertTrue("${p.label} foilAccent vs surfaceAlt ($foilVsSurfaceAlt) < 4.6", foilVsSurfaceAlt >= 4.6f)

            val secVsBg = ReaderPalettes.contrastRatio(p.accentSecondary, p.bg)
            val secVsSurface = ReaderPalettes.contrastRatio(p.accentSecondary, p.surface)
            val secVsSurfaceAlt = ReaderPalettes.contrastRatio(p.accentSecondary, p.surfaceAlt)
            assertTrue("${p.label} accentSecondary vs bg ($secVsBg) < 4.6", secVsBg >= 4.6f)
            assertTrue("${p.label} accentSecondary vs surface ($secVsSurface) < 4.6", secVsSurface >= 4.6f)
            assertTrue("${p.label} accentSecondary vs surfaceAlt ($secVsSurfaceAlt) < 4.6", secVsSurfaceAlt >= 4.6f)

            // Also verify primary accent, playbackAccent, and badgeWarnFg across bg, surface, surfaceAlt
            for ((slotName, fg) in listOf(
                "accent" to p.accent,
                "playbackAccent" to p.playbackAccent,
                "badgeWarnFg" to p.badgeWarnFg
            )) {
                assertTrue("${p.label} $slotName vs bg < 4.6", ReaderPalettes.contrastRatio(fg, p.bg) >= 4.6f)
                assertTrue("${p.label} $slotName vs surface < 4.6", ReaderPalettes.contrastRatio(fg, p.surface) >= 4.6f)
                assertTrue("${p.label} $slotName vs surfaceAlt < 4.6", ReaderPalettes.contrastRatio(fg, p.surfaceAlt) >= 4.6f)
            }

            // WAV export orb frosted glass pill readout (>= 10:1 AAA over both unfilled <50% and wave-filled >=50%)
            val pillOverUnfilledOrb = p.exportLabelBackground.compositeOver(p.surfaceAlt)
            val pillOverLiquidWave = p.exportLabelBackground.compositeOver(p.progressAccent)
            val orbEmptyContrast = ReaderPalettes.contrastRatio(p.text, pillOverUnfilledOrb)
            val orbWaveContrast = ReaderPalettes.contrastRatio(p.text, pillOverLiquidWave)
            assertTrue("${p.label} WAV orb pill <50% contrast ($orbEmptyContrast) < 10.0", orbEmptyContrast >= 10.0f)
            assertTrue("${p.label} WAV orb pill >=50% contrast ($orbWaveContrast) < 10.0", orbWaveContrast >= 10.0f)
        }

        // Optical palette morphing interpolation invariants (including accentSecondary, auroraTertiary, foilAccent)
        val midAmoled = ReaderPalettes.lerpPalette(ReaderPalettes.Dark, ReaderPalettes.Amoled, 0.5f)
        assertEquals(0.5f, midAmoled.amoledFactor, 1e-4f)
        val fullAmoled = ReaderPalettes.lerpPalette(ReaderPalettes.Dark, ReaderPalettes.Amoled, 1.0f)
        assertEquals(1.0f, fullAmoled.amoledFactor, 1e-4f)
        assertEquals(0f, ReaderPalettes.relativeLuminance(fullAmoled.bg), 1e-6f)

        val midSakuraSolaris = ReaderPalettes.lerpPalette(ReaderPalettes.Sakura, ReaderPalettes.Solaris, 0.5f)
        assertNotEquals(ReaderPalettes.Sakura.accentSecondary, midSakuraSolaris.accentSecondary)
        assertNotEquals(ReaderPalettes.Sakura.auroraTertiary, midSakuraSolaris.auroraTertiary)
        assertNotEquals(ReaderPalettes.Sakura.foilAccent, midSakuraSolaris.foilAccent)

        val midSepia = ReaderPalettes.lerpPalette(ReaderPalettes.Light, ReaderPalettes.Sepia, 0.4f)
        assertTrue(midSepia.readerBg.red in 0f..1f && midSepia.accent.alpha in 0f..1f)

        // Resilient JSON decoding fallback for unknown theme names -> DARK without losing payload data
        val json = Json { ignoreUnknownKeys = true; coerceInputValues = true }
        val decodedSakura = json.decodeFromString<LibraryStorePayload>(
            """{"preferences":{"theme":"SAKURA","speed":1.35}}"""
        )
        assertEquals(ReaderThemeId.SAKURA, decodedSakura.preferences.theme)
        assertEquals(1.35f, decodedSakura.preferences.speed, 1e-4f)

        val decodedUnknown = json.decodeFromString<LibraryStorePayload>(
            """{"preferences":{"theme":"UNKNOWN_FUTURE_PALETTE","speed":1.45}}"""
        )
        assertEquals(ReaderThemeId.DARK, decodedUnknown.preferences.theme)
        assertEquals(1.45f, decodedUnknown.preferences.speed, 1e-4f)

        // Verify all 4 AGSL shaders declare required entry points and live uniforms
        for (agsl in listOf(
            PhononShaders.NEBULA_AGSL,
            PhononShaders.HOLOGRAPHIC_FOIL_AGSL,
            PhononShaders.ACOUSTIC_ORB_AGSL,
            PhononShaders.OPTICAL_GLASS_AGSL
        )) {
            assertTrue(agsl.contains("half4 main(float2 fragCoord)"))
            assertTrue(agsl.contains("uniform float2 u_resolution;"))
            assertTrue(agsl.contains("uniform float u_time;"))
        }
        assertTrue(PhononShaders.NEBULA_AGSL.contains("uniform float u_speakingEnergy;"))
        assertTrue(PhononShaders.NEBULA_AGSL.contains("uniform float u_amoledFactor;"))
        assertTrue(PhononShaders.NEBULA_AGSL.contains("uniform float3 u_auroraC;"))
        assertTrue(PhononShaders.OPTICAL_GLASS_AGSL.contains("uniform float u_cornerRadius;"))
        assertTrue(PhononShaders.OPTICAL_GLASS_AGSL.contains("uniform float u_tiltX;"))
        assertTrue(PhononShaders.OPTICAL_GLASS_AGSL.contains("uniform float u_tiltY;"))
    }

    @Test
    fun generativeCoverArtEngineMapsDeterministicallyAcrossAllFiveCollectorMotifs() {
        val specA1 = Spatial3DMath.computeGenerativeCoverSpec("The Left Hand of Darkness", "Ursula K. Le Guin")
        val specA2 = Spatial3DMath.computeGenerativeCoverSpec("  the left hand of darkness ", "URSULA K. LE GUIN ")
        assertEquals("Normalized title+author must produce identical deterministic spec", specA1, specA2)
        assertEquals("LH", specA1.monogram)
        assertTrue(specA1.ringCount in 3..6)
        assertTrue(specA1.symmetryOrder in 5..8)
        assertTrue(specA1.colorMixA in 0f..1f && specA1.colorMixB in 0f..1f && specA1.geometryPhase in 0f..1f)

        // Verify monogram extraction edge cases
        assertEquals("DU", Spatial3DMath.computeGenerativeCoverSpec("Dune", "Frank Herbert").monogram)
        assertEquals("UE", Spatial3DMath.computeGenerativeCoverSpec("   ", "").monogram)

        // Verify deterministic spread covers all 5 collector motifs
        val discoveredMotifs = mutableSetOf<GenerativeCoverMotif>()
        for (idx in 1..80) {
            val spec = Spatial3DMath.computeGenerativeCoverSpec(
                title = "Collector Folio Volume $idx",
                author = "Author Persona ${idx * 7}"
            )
            discoveredMotifs.add(spec.motif)
            for (palette in ReaderPalettes.all) {
                val colors = resolveGenerativeEditionColors(spec, palette)
                val surfaces = resolveGenerativeCoverSurfaceColors(colors, palette)
                assertTrue(colors.primaryTint.alpha == 1f)
                assertTrue(colors.secondaryTint.alpha == 1f)
                assertTrue(colors.foilTint.alpha == 1f)

                // Luminance-aware foil & primary rubric contrast (>= 4.8:1) across cloth, seal, medallion & cartouche
                for ((surfName, surfColor) in listOf(
                    "clothTop" to surfaces.clothTop,
                    "clothMid" to surfaces.clothMid,
                    "clothBottom" to surfaces.clothBottom,
                    "sealSurface" to surfaces.sealSurface,
                    "medallionSurface" to surfaces.medallionSurface,
                    "cartoucheSurface" to surfaces.cartoucheSurface
                )) {
                    val foilContrast = ReaderPalettes.contrastRatio(colors.foilTint, surfColor)
                    val rubricContrast = ReaderPalettes.contrastRatio(colors.primaryTint, surfColor)
                    assertTrue(
                        "${palette.label} edition#$idx foilTint vs $surfName ($foilContrast) < 4.8",
                        foilContrast >= 4.8f
                    )
                    assertTrue(
                        "${palette.label} edition#$idx primaryTint vs $surfName ($rubricContrast) < 4.8",
                        rubricContrast >= 4.8f
                    )
                }
                val titleContrast = ReaderPalettes.contrastRatio(palette.text, surfaces.cartoucheSurface)
                val authorContrast = ReaderPalettes.contrastRatio(palette.textMuted, surfaces.cartoucheSurface)
                assertTrue("${palette.label} cartouche title contrast ($titleContrast) < 7.0", titleContrast >= 7.0f)
                assertTrue("${palette.label} cartouche author contrast ($authorContrast) < 4.8", authorContrast >= 4.8f)
            }
        }
        assertEquals(
            "All 5 collector motifs must be reachable deterministically",
            GenerativeCoverMotif.entries.toSet(),
            discoveredMotifs
        )
    }

    @Test
    fun twoTierAdaptiveFrameClockTransitionsBetweenFullRateAmbient30FpsAndSuspended() {
        // 1. Active transition, scroll, drag-orbit, speech, ring-down, OCR, or WAV export -> FULL_RATE (0L)
        val fullRate = resolveAdaptiveClockMode(
            isResumed = true,
            motionScale = 1.0f,
            isFullRateRequested = true,
            isAmbientArtVisible = true
        )
        assertEquals(ShaderClockMode.FULL_RATE, fullRate)
        assertEquals(0L, fullRate.frameIntervalNanos)

        // 2. Sitting visibly on LibraryScreen after 2.5s entrance settle -> AMBIENT_30FPS (33_333_333L), never frozen!
        val libraryAmbient = resolveAdaptiveClockMode(
            isResumed = true,
            motionScale = 1.0f,
            isFullRateRequested = false,
            isAmbientArtVisible = true
        )
        assertEquals(ShaderClockMode.AMBIENT_30FPS, libraryAmbient)
        assertEquals(33_333_333L, libraryAmbient.frameIntervalNanos)

        // 3. Calm static text reading in ReaderScreen with speech stopped -> SUSPENDED (0 fps)
        val calmReading = resolveAdaptiveClockMode(
            isResumed = true,
            motionScale = 1.0f,
            isFullRateRequested = false,
            isAmbientArtVisible = false
        )
        assertEquals(ShaderClockMode.SUSPENDED, calmReading)

        // 4. App backgrounded (!RESUMED) -> SUSPENDED even if fullRate or ambient is requested
        assertEquals(
            ShaderClockMode.SUSPENDED,
            resolveAdaptiveClockMode(
                isResumed = false,
                motionScale = 1.0f,
                isFullRateRequested = true,
                isAmbientArtVisible = true
            )
        )

        // 5. System Reduce Motion (motionScale == 0f) -> SUSPENDED in all states
        assertEquals(
            ShaderClockMode.SUSPENDED,
            resolveAdaptiveClockMode(
                isResumed = true,
                motionScale = 0f,
                isFullRateRequested = true,
                isAmbientArtVisible = true
            )
        )
    }

    @Test
    fun allFourAgslShadersPassStaticGlslEsAndSpirvSafetyAudit() {
        val shaders = mapOf(
            "NEBULA_AGSL" to PhononShaders.NEBULA_AGSL,
            "HOLOGRAPHIC_FOIL_AGSL" to PhononShaders.HOLOGRAPHIC_FOIL_AGSL,
            "ACOUSTIC_ORB_AGSL" to PhononShaders.ACOUSTIC_ORB_AGSL,
            "OPTICAL_GLASS_AGSL" to PhononShaders.OPTICAL_GLASS_AGSL
        )

        for ((name, rawSource) in shaders) {
            val source = rawSource.lineSequence()
                .map { it.substringBefore("//") }
                .joinToString("\n")

            // 1. Zero unguarded normalize(...) calls allowed anywhere (prevents 0.0 / 0.0 NaN poison)
            val normalizeCalls = extractFunctionCalls(source, "normalize")
            assertTrue(
                "$name contains unguarded normalize(...) call(s): $normalizeCalls",
                normalizeCalls.isEmpty()
            )

            // 2. Every pow(base, exp) must NOT be pow(..., 2.0) and must wrap base in max( or abs(
            val powCalls = extractFunctionCalls(source, "pow")
            for (args in powCalls) {
                assertEquals("$name pow() must have 2 args: $args", 2, args.size)
                val base = args[0].trim()
                val exp = args[1].trim()
                assertFalse(
                    "$name uses pow($base, $exp); square via direct multiplication to avoid negative-base NaN",
                    exp == "2.0" || exp == "2.0f" || exp == "2"
                )
                assertTrue(
                    "$name pow($base, $exp) base must be wrapped in max(...) or abs(...)",
                    base.startsWith("max(") || base.startsWith("abs(")
                )
            }

            // 3. Every smoothstep(edge0, edge1, x) must have strictly ascending edge0 < edge1
            val smoothstepCalls = extractFunctionCalls(source, "smoothstep")
            assertTrue("$name should contain smoothstep calls", smoothstepCalls.isNotEmpty())
            for (args in smoothstepCalls) {
                assertEquals("$name smoothstep() must have 3 args: $args", 3, args.size)
                val edge0 = args[0].trim()
                val edge1 = args[1].trim()
                val lit0 = edge0.toFloatOrNull()
                val lit1 = edge1.toFloatOrNull()
                if (lit0 != null && lit1 != null) {
                    assertTrue(
                        "$name descending smoothstep($edge0, $edge1, ...) is UB in AGSL/SPIR-V",
                        lit0 < lit1
                    )
                } else {
                    // Expression edges such as (surface - 0.035, surface + 0.035) must not be (expr + c, expr - c)
                    assertFalse(
                        "$name expression smoothstep($edge0, $edge1, ...) appears inverted",
                        edge0.contains("+") && edge1.contains("-")
                    )
                }
            }
        }
    }

    @Test
    fun pageCurlActiveStageScaleAndReturningLeafAlphaAreContinuousAcrossZeroOnset() {
        val rest = Spatial3DMath.computePageTurnTransform(0f, reducedMotion = false)
        assertEquals(1.0f, rest.activeStageScale, 1e-5f)
        assertEquals(0.0f, rest.returningLeafAlpha, 1e-5f)
        assertEquals(0.0f, rest.foreEdgeStackReveal, 1e-5f)

        // Forward curl onset (0 -> -0.002 -> -0.005 -> -1.0): active stage stays continuous at 1.0,
        // while underneath next-chapter page rises 0.965 -> 1.0
        val fwd002 = Spatial3DMath.computePageTurnTransform(-0.002f, reducedMotion = false)
        val fwd005 = Spatial3DMath.computePageTurnTransform(-0.005f, reducedMotion = false)
        val fwdFull = Spatial3DMath.computePageTurnTransform(-1.0f, reducedMotion = false)
        assertTrue(abs(fwd002.activeStageScale - 1.0f) < 0.001f)
        assertTrue(abs(fwd005.activeStageScale - 1.0f) < 0.001f)
        assertEquals(1.0f, fwdFull.underPageScale, 1e-4f)
        assertTrue(fwd002.foreEdgeStackReveal < 0.05f)

        // Backward return onset (0 -> +0.002 -> +0.005 -> +0.50 -> +1.0):
        // Uncovered active reading stage underneath MUST start continuously at 1.0 (delta < 0.001 at +0.002!)
        // and recede smoothly toward 0.965 without a single-frame 3.5% snap jump!
        val back002 = Spatial3DMath.computePageTurnTransform(0.002f, reducedMotion = false)
        val back005 = Spatial3DMath.computePageTurnTransform(0.005f, reducedMotion = false)
        val backMid = Spatial3DMath.computePageTurnTransform(0.50f, reducedMotion = false)
        val backFull = Spatial3DMath.computePageTurnTransform(1.0f, reducedMotion = false)

        assertTrue(
            "Backward curl onset at +0.002 must stay within 0.001 of 1.0 (was ${back002.activeStageScale})",
            abs(back002.activeStageScale - 1.0f) < 0.001f
        )
        assertTrue(
            "Backward curl onset at +0.005 must stay within 0.001 of 1.0 (was ${back005.activeStageScale})",
            abs(back005.activeStageScale - 1.0f) < 0.001f
        )
        assertEquals(back002.underPageScale, back002.activeStageScale, 1e-5f)
        assertTrue(1.0f > back005.activeStageScale)
        assertTrue(back005.activeStageScale > backMid.activeStageScale)
        assertTrue(backMid.activeStageScale > backFull.activeStageScale)
        assertEquals(0.965f, backFull.activeStageScale, 1e-4f)

        // Returning previous-chapter leaf alpha ramps smoothly from 0 -> 1 over [0, 0.09] without 0.35 pop
        assertTrue(back002.returningLeafAlpha in 0.01f..0.04f)
        val back045 = Spatial3DMath.computePageTurnTransform(0.045f, reducedMotion = false)
        assertEquals(0.5f, back045.returningLeafAlpha, 1e-3f)
        val back090 = Spatial3DMath.computePageTurnTransform(0.09f, reducedMotion = false)
        assertEquals(1.0f, back090.returningLeafAlpha, 1e-4f)
        assertTrue(back002.foreEdgeStackReveal < 0.05f)
    }

    @Test
    fun chapterOpeningDropCapElidesInitialLetterAndScopesGlowStrictlyToFirstSentence() {
        val heading = ParagraphBlock(
            index = 0,
            text = "Chapter I · Loomings",
            kind = BlockKind.HEADING,
            headingLevel = 1,
            chunkIndices = listOf(0)
        )
        val openingPara = ParagraphBlock(
            index = 1,
            text = "Call me Ishmael. Some years ago—never mind how long precisely—having little money in my purse, I thought I would sail.",
            kind = BlockKind.PARAGRAPH,
            chunkIndices = listOf(1, 2)
        )
        val chunks = listOf(
            SpeechChunk(0, "Chapter I · Loomings", paragraphIndex = 0, isHeading = true),
            SpeechChunk(1, "Call me Ishmael.", paragraphIndex = 1),
            SpeechChunk(
                2,
                "Some years ago—never mind how long precisely—having little money in my purse, I thought I would sail.",
                paragraphIndex = 1
            )
        )
        val section = DocumentSection(
            index = 0,
            title = "Chapter I",
            paragraphs = listOf(heading, openingPara),
            chunks = chunks
        )

        assertEquals(1, findOpeningDropCapParagraphIndex(section))
        val dropCap = resolveParagraphDropCapLetter(openingPara, section)
        assertEquals('C', dropCap)

        // Chunk 0 elides consumed 'C' -> "all me Ishmael." (15 chars, span [0..14]), chunk 1 renders intact
        val rendered0 = renderDropCapAwareChunkText(chunks[1].text, chunkPositionInParagraph = 0, dropCapLetter = dropCap)
        val rendered1 = renderDropCapAwareChunkText(chunks[2].text, chunkPositionInParagraph = 1, dropCapLetter = dropCap)
        assertEquals("all me Ishmael.", rendered0)
        assertEquals(chunks[2].text, rendered1)

        // Drop-cap medallion glows ONLY during sentence 0 (chunkIndex == 1) and settles on sentence 1+ (chunkIndex == 2)
        assertTrue(isDropCapMedallionActive(isParagraphActive = true, paragraph = openingPara, activeChunkIndex = 1))
        assertFalse(isDropCapMedallionActive(isParagraphActive = true, paragraph = openingPara, activeChunkIndex = 2))
        assertFalse(isDropCapMedallionActive(isParagraphActive = false, paragraph = openingPara, activeChunkIndex = 1))

        // Opening dialogue starting with a smart quote disables drop-cap cleanly rather than shifting to paragraph 2
        val quotedOpening = ParagraphBlock(
            index = 0,
            text = "“Call me Ishmael,” he said quietly across the harbor tavern table.",
            kind = BlockKind.PARAGRAPH,
            chunkIndices = listOf(0)
        )
        val followUpPara = ParagraphBlock(
            index = 1,
            text = "Outside, the cold Atlantic surf rolled against the stone pier.",
            kind = BlockKind.PARAGRAPH,
            chunkIndices = listOf(1)
        )
        val dialogueSection = DocumentSection(
            index = 1,
            title = "Chapter II",
            paragraphs = listOf(quotedOpening, followUpPara),
            chunks = listOf(
                SpeechChunk(0, quotedOpening.text, paragraphIndex = 0),
                SpeechChunk(1, followUpPara.text, paragraphIndex = 1)
            )
        )
        assertEquals(-1, findOpeningDropCapParagraphIndex(dialogueSection))
    }

    private fun extractFunctionCalls(source: String, functionName: String): List<List<String>> {
        val results = mutableListOf<List<String>>()
        val regex = Regex("\\b$functionName\\s*\\(")
        for (match in regex.findAll(source)) {
            val openParenIdx = match.range.last
            var depth = 1
            var cursor = openParenIdx + 1
            val currentArg = StringBuilder()
            val args = mutableListOf<String>()
            while (cursor < source.length && depth > 0) {
                val ch = source[cursor]
                when {
                    ch == '(' -> {
                        depth++
                        currentArg.append(ch)
                    }
                    ch == ')' -> {
                        depth--
                        if (depth == 0) {
                            args.add(currentArg.toString().trim())
                        } else {
                            currentArg.append(ch)
                        }
                    }
                    ch == ',' && depth == 1 -> {
                        args.add(currentArg.toString().trim())
                        currentArg.setLength(0)
                    }
                    else -> currentArg.append(ch)
                }
                cursor++
            }
            if (depth == 0) {
                results.add(args)
            }
        }
        return results
    }
}
