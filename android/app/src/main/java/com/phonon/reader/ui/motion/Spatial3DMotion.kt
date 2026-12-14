package com.phonon.reader.ui.motion

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.util.LruCache
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoStories
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.PictureAsPdf
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.shaders.ShaderTimeSource
import com.phonon.reader.ui.shaders.holographicFoilSheen
import com.phonon.reader.ui.theme.LocalReaderPalette
import com.phonon.reader.ui.theme.ReaderPalette
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sign
import kotlin.math.sin
import kotlin.math.sqrt

@Immutable
data class TiltVector(
    val x: Float,
    val y: Float
)

@Immutable
data class SpringStep(
    val position: Float,
    val velocity: Float
)

@Immutable
data class CoverFlowTransform(
    val normalizedOffset: Float,
    val rotationYDeg: Float,
    val rotationXDeg: Float,
    val scale: Float,
    val alpha: Float,
    val verticalArchPx: Float,
    val parallaxShiftPx: Float,
    val focalElevation: Float = 0f,
    val focalSheenBoost: Float = 0f
)

@Immutable
data class VaultScrollTransform(
    val normalizedEdgeOffset: Float,
    val rotationXDeg: Float,
    val scale: Float,
    val alpha: Float
)

@Immutable
data class PageTurnTransform(
    val clampedProgress: Float,
    val rotationYDeg: Float,
    val spineCreaseAlpha: Float,
    val castShadowAlpha: Float,
    val underPageScale: Float,
    val underPageAlpha: Float,
    val isForwardCurl: Boolean = true,
    val foldCrestNormalizedX: Float = 1f,
    val foldSpecularAlpha: Float = 0f,
    val reversePaperStripWidthFactor: Float = 0f,
    val foreEdgeStackReveal: Float = 0f,
    val activeStageScale: Float = 1f,
    val returningLeafAlpha: Float = 0f
)

@Immutable
data class PortalTransform(
    val libraryScale: Float,
    val libraryRotationYDeg: Float,
    val libraryRotationXDeg: Float,
    val libraryAlpha: Float,
    val readerScale: Float,
    val readerRotationYDeg: Float,
    val readerAlpha: Float,
    val scrimAlpha: Float,
    val spineShadowAlpha: Float
)

@Immutable
data class PortalCoverSwingTransform(
    val coverRotationYDeg: Float,
    val isShowingFlyleaf: Boolean,
    val boardScale: Float,
    val boardAlpha: Float,
    val flyleafSpineShadowAlpha: Float,
    val fannedPagesSpread: Float,
    val fannedPagesAlpha: Float
)

@Immutable
data class HardcoverGeometryProjection(
    val foreEdgeWidthFactor: Float,
    val bottomEdgeHeightFactor: Float,
    val spineWrapWidthFactor: Float,
    val headbandRevealFactor: Float,
    val boardOverhangFactor: Float,
    val frenchJointRidgeAlpha: Float
)

@Immutable
data class CoverInnerParallax(
    val backgroundOffsetXFactor: Float,
    val backgroundOffsetYFactor: Float,
    val foilFrameOffsetXFactor: Float,
    val foilFrameOffsetYFactor: Float,
    val titlePlateOffsetXFactor: Float,
    val titlePlateOffsetYFactor: Float
)

@Immutable
data class CornerTorqueTransform(
    val rotationXDeg: Float,
    val rotationYDeg: Float,
    val scale: Float
)

@Immutable
data class PlinthLevitationShadow(
    val verticalOffsetFactor: Float,
    val shadowScaleFactor: Float,
    val shadowAlphaFactor: Float
)

@Immutable
data class ManuscriptStats(
    val wordCount: Int,
    val estimatedMinutes: Int
)

enum class GenerativeCoverMotif(val badgeLabel: String) {
    CELESTIAL_ASTROLABE("ASTROLABE"),
    BAUHAUS_CHROMATIC_ARCHES("BAUHAUS"),
    BOTANICAL_WAVE_CONTOURS("BOTANICA"),
    PRISMATIC_CRYSTAL_LATTICE("PRISM"),
    HORIZON_SOUNDSCAPE("HORIZON")
}

@Immutable
data class GenerativeCoverSpec(
    val motif: GenerativeCoverMotif,
    val seedHash: Int,
    val colorMixA: Float,
    val colorMixB: Float,
    val geometryPhase: Float,
    val ringCount: Int,
    val symmetryOrder: Int,
    val monogram: String
)

@Immutable
data class GenerativeEditionColors(
    val primaryTint: Color,
    val secondaryTint: Color,
    val foilTint: Color,
    val spineTint: Color
)

@Immutable
data class GenerativeCoverSurfaceColors(
    val clothTop: Color,
    val clothMid: Color,
    val clothBottom: Color,
    val sealSurface: Color,
    val medallionSurface: Color,
    val cartoucheSurface: Color
)

/**
 * Pure-Kotlin 3D perspective, spring physics, prosody cadence, hardcover geometry,
 * corner-torque, cover-flow, and dual-leaf page-turn solver.
 * Free of Android framework calls so every projection & invariant is fast-testable on JVM.
 */
object Spatial3DMath {

    const val POST_PAUSE_RING_DOWN_SECONDS = 0.60f

    fun clampTiltVector(x: Float, y: Float, maxMagnitude: Float = 1f): TiltVector {
        val limit = maxMagnitude.coerceAtLeast(0f)
        if (limit == 0f) return TiltVector(0f, 0f)
        val sx = if (x.isFinite()) x else 0f
        val sy = if (y.isFinite()) y else 0f
        val mag = hypot(sx, sy)
        return if (mag <= limit || mag == 0f) {
            TiltVector(sx, sy)
        } else {
            val scale = limit / mag
            TiltVector(sx * scale, sy * scale)
        }
    }

    fun lowPassFilter(
        current: Float,
        target: Float,
        dtSeconds: Float,
        smoothingRate: Float = 10f
    ): Float {
        if (!current.isFinite()) return if (target.isFinite()) target else 0f
        if (!target.isFinite()) return current
        val dt = dtSeconds.coerceIn(0f, 0.1f)
        val alpha = 1f - exp(-smoothingRate.coerceAtLeast(0.1f) * dt)
        return current + (target - current) * alpha
    }

    fun stepSpring(
        position: Float,
        velocity: Float,
        target: Float,
        stiffness: Float = 260f,
        dampingRatio: Float = 0.82f,
        dtSeconds: Float
    ): SpringStep {
        val dt = dtSeconds.coerceIn(0f, 0.033f)
        if (dt == 0f) return SpringStep(position, velocity)
        val k = stiffness.coerceAtLeast(1f)
        val c = 2f * dampingRatio.coerceAtLeast(0.05f) * sqrt(k)
        val displacement = position - target
        val accel = -k * displacement - c * velocity
        val nextVel = velocity + accel * dt
        val nextPos = position + nextVel * dt
        return if (abs(nextPos - target) < 0.0005f && abs(nextVel) < 0.002f) {
            SpringStep(target, 0f)
        } else {
            SpringStep(nextPos, nextVel)
        }
    }

    /**
     * Synthesizes a living vocal prosody energy envelope in [0f, 1f]:
     * - Asymmetrical syllabic bursts (fast glottal attack, exponential vocal-tract decay)
     * - Phrase-level breathing swells & micro-cadence modulation
     * - Smooth vocal attack on play and graceful 600ms post-pause acoustic ring-down decay
     */
    fun computeProsodyEnergy(
        timeSeconds: Float,
        isSpeaking: Boolean,
        isBuffering: Boolean = false,
        timeSinceSpeakStartSeconds: Float = 1f,
        timeSincePauseSeconds: Float = 1f,
        speed: Float = 1.0f,
        reducedMotion: Boolean = false
    ): Float {
        if (reducedMotion) {
            return when {
                isSpeaking -> 0.72f
                isBuffering -> 0.45f
                else -> 0.10f
            }
        }

        val t = if (timeSeconds.isFinite()) timeSeconds else 0f
        val safeSpeed = if (speed.isFinite()) speed.coerceIn(0.5f, 2.0f) else 1.0f

        if (isSpeaking) {
            val rate = 0.80f + 0.22f * safeSpeed
            val rawPhase = (t * 3.65f * rate) % 1f
            val sylPhase = if (rawPhase < 0f) rawPhase + 1f else rawPhase

            // Asymmetrical syllable burst: sharp 18% glottal attack, smooth exponential decay
            val attackSlope = (sylPhase / 0.18f).coerceIn(0f, 1f)
            val decayTail = exp(-(sylPhase - 0.18f).coerceAtLeast(0f) * 2.85f)
            val stressVar = 0.70f + 0.30f * (0.5f + 0.5f * sin(t * 11.3f * rate + 0.45f * cos(t * 4.1f)))
            val syllableBurst = attackSlope * decayTail * stressVar

            // Phrase-level breathing swell (~0.35 Hz) & cadence inflection
            val phraseWave = 0.5f + 0.5f * sin(t * 2.15f - 0.48f * cos(t * 0.78f))
            val phraseSwell = 0.48f + 0.52f * phraseWave
            val cadenceMod = 0.88f + 0.12f * sin(t * 6.3f)

            val vocalCadence = (0.24f + 0.76f * syllableBurst * phraseSwell * cadenceMod).coerceIn(0.20f, 1.0f)
            val dtSpeak = if (timeSinceSpeakStartSeconds.isFinite()) timeSinceSpeakStartSeconds.coerceAtLeast(0f) else 1f
            val onsetAttack = (1f - exp(-dtSpeak / 0.085f)).coerceIn(0f, 1f)
            return (0.10f + (vocalCadence - 0.10f) * onsetAttack).coerceIn(0f, 1f)
        }

        if (isBuffering) {
            return (0.34f + 0.18f * (0.5f + 0.5f * sin(t * 3.15f))).coerceIn(0f, 1f)
        }

        // Paused: smooth 600ms post-pause acoustic ring-down into resting ambient floor
        val dtPause = if (timeSincePauseSeconds.isFinite()) timeSincePauseSeconds.coerceAtLeast(0f) else 1f
        if (dtPause < POST_PAUSE_RING_DOWN_SECONDS) {
            val norm = (dtPause / POST_PAUSE_RING_DOWN_SECONDS).coerceIn(0f, 1f)
            val quadraticDecay = (1f - norm) * (1f - norm)
            val resonanceTail = 0.76f + 0.24f * cos(dtPause * 18.5f)
            return (0.08f + 0.64f * quadraticDecay * resonanceTail).coerceIn(0.08f, 1f)
        }

        return 0.08f
    }

    /**
     * Hit-point-aware 3D corner torque on tactile press:
     * Touching top-left `(nx = -1, ny = -1)` depresses top-left into +Z (`rotationX > 0, rotationY < 0`);
     * touching right edge `(nx = +1, ny = 0)` tips right edge down into +Z (`rotationY > 0`).
     */
    fun computeCornerTorque(
        hitNormalizedX: Float,
        hitNormalizedY: Float,
        pressProgress: Float,
        maxPitchXDeg: Float = 9f,
        maxRollYDeg: Float = 11f,
        directionalTiltYDeg: Float = 0f,
        pressedScale: Float = 0.94f,
        reducedMotion: Boolean = false
    ): CornerTorqueTransform {
        val nx = if (hitNormalizedX.isFinite()) hitNormalizedX.coerceIn(-1f, 1f) else 0f
        val ny = if (hitNormalizedY.isFinite()) hitNormalizedY.coerceIn(-1f, 1f) else 0f
        val p = if (pressProgress.isFinite()) pressProgress.coerceIn(-0.30f, 1.35f) else 0f
        val scale = (1f - (1f - pressedScale) * p).coerceIn(0.76f, 1.08f)

        if (reducedMotion || abs(p) < 1e-4f) {
            return CornerTorqueTransform(
                rotationXDeg = 0f,
                rotationYDeg = 0f,
                scale = scale
            )
        }

        val safePitch = maxPitchXDeg.coerceAtLeast(0f)
        val safeRoll = maxRollYDeg.coerceAtLeast(0f)
        val dirTilt = if (directionalTiltYDeg.isFinite()) directionalTiltYDeg else 0f

        val rotX = (-ny * safePitch * p).coerceIn(-30f, 30f)
        val rotY = ((nx * safeRoll + dirTilt * 0.65f) * p).coerceIn(-34f, 34f)

        return CornerTorqueTransform(
            rotationXDeg = rotX,
            rotationYDeg = rotY,
            scale = scale
        )
    }

    /**
     * Angle-coupled dynamic hardcover foreshortening:
     * - Tilting left (`tiltX < 0`) widens the right fore-edge paper block & board overhang shadow.
     * - Tilting right (`tiltX > 0`) foreshortens the fore-edge and rolls the left cloth spine
     *   cylinder + top/bottom woven headband caps into view.
     */
    fun computeHardcoverGeometry(
        tiltX: Float,
        tiltY: Float,
        reducedMotion: Boolean = false
    ): HardcoverGeometryProjection {
        if (reducedMotion) {
            return HardcoverGeometryProjection(
                foreEdgeWidthFactor = 1f,
                bottomEdgeHeightFactor = 1f,
                spineWrapWidthFactor = 0.22f,
                headbandRevealFactor = 0.30f,
                boardOverhangFactor = 1f,
                frenchJointRidgeAlpha = 0.38f
            )
        }

        val tx = if (tiltX.isFinite()) tiltX.coerceIn(-1f, 1f) else 0f
        val ty = if (tiltY.isFinite()) tiltY.coerceIn(-1f, 1f) else 0f

        val foreEdge = if (tx <= 0f) {
            1.0f + (-tx) * 0.85f
        } else {
            (1.0f - tx * 0.80f).coerceAtLeast(0.18f)
        }

        val bottomEdge = if (ty <= 0f) {
            1.0f + (-ty) * 0.65f
        } else {
            (1.0f - ty * 0.72f).coerceAtLeast(0.24f)
        }

        val spineWrap = (0.20f + tx * 0.80f).coerceIn(0.06f, 1.0f)
        val headband = (0.26f + tx.coerceAtLeast(0f) * 0.74f + (-ty).coerceAtLeast(0f) * 0.18f)
            .coerceIn(0.16f, 1.0f)
        val overhang = (1.0f + (-tx) * 0.45f).coerceIn(0.55f, 1.45f)
        val ridgeAlpha = (0.36f + 0.50f * (0.5f - tx * 0.5f) + 0.12f * abs(ty)).coerceIn(0.18f, 0.96f)

        return HardcoverGeometryProjection(
            foreEdgeWidthFactor = foreEdge,
            bottomEdgeHeightFactor = bottomEdge,
            spineWrapWidthFactor = spineWrap,
            headbandRevealFactor = headband,
            boardOverhangFactor = overhang,
            frenchJointRidgeAlpha = ridgeAlpha
        )
    }

    /**
     * Differential 3-plane inner cover parallax factors for background cloth/art,
     * mid-plane metallic foil border frame, and elevated foreground title/emblem plate.
     */
    fun computeCoverPlaneParallax(
        tiltX: Float,
        tiltY: Float,
        reducedMotion: Boolean = false
    ): CoverInnerParallax {
        if (reducedMotion) {
            return CoverInnerParallax(0f, 0f, 0f, 0f, 0f, 0f)
        }
        val tx = if (tiltX.isFinite()) tiltX.coerceIn(-1f, 1f) else 0f
        val ty = if (tiltY.isFinite()) tiltY.coerceIn(-1f, 1f) else 0f
        return CoverInnerParallax(
            backgroundOffsetXFactor = -tx * 0.45f,
            backgroundOffsetYFactor = -ty * 0.42f,
            foilFrameOffsetXFactor = tx * 0.34f,
            foilFrameOffsetYFactor = ty * 0.30f,
            titlePlateOffsetXFactor = tx * 0.86f,
            titlePlateOffsetYFactor = ty * 0.78f
        )
    }

    /**
     * Computes 3D Cover-Flow card rotation, Z-depth scale, focal boost, and parallax offset
     * from an item's center relative to the LazyRow viewport center.
     */
    fun computeCoverFlowTransform(
        itemCenterPx: Float,
        viewportCenterPx: Float,
        viewportSpanPx: Float,
        maxRotationDeg: Float = 34f,
        minScale: Float = 0.82f,
        reducedMotion: Boolean = false
    ): CoverFlowTransform {
        val halfSpan = (viewportSpanPx * 0.5f).coerceAtLeast(1f)
        val rawNorm = ((itemCenterPx - viewportCenterPx) / halfSpan).let {
            if (it.isFinite()) it.coerceIn(-1.25f, 1.25f) else 0f
        }
        val clampedNorm = rawNorm.coerceIn(-1f, 1f)
        val distance = abs(clampedNorm)
        val focal = (1f - (distance / 0.42f).coerceIn(0f, 1f)).let { it * it * (3f - 2f * it) }

        if (reducedMotion) {
            val subtleScale = 1f - 0.05f * distance
            return CoverFlowTransform(
                normalizedOffset = clampedNorm,
                rotationYDeg = 0f,
                rotationXDeg = 0f,
                scale = subtleScale,
                alpha = (1f - 0.18f * distance).coerceIn(0.75f, 1f),
                verticalArchPx = 0f,
                parallaxShiftPx = 0f,
                focalElevation = focal,
                focalSheenBoost = 0f
            )
        }

        // Smooth S-curve falloff so the centered book locks flat and side books fan into 3D space
        val eased = distance * distance * (3f - 2f * distance)
        val rotY = -clampedNorm * maxRotationDeg
        val rotX = eased * 4.5f
        val scale = (1f - (1f - minScale) * eased).coerceIn(minScale, 1f)
        val alpha = (1f - 0.24f * eased).coerceIn(0.68f, 1f)
        val archPx = eased * 18f
        val parallaxPx = -clampedNorm * 16f

        return CoverFlowTransform(
            normalizedOffset = clampedNorm,
            rotationYDeg = rotY,
            rotationXDeg = rotX,
            scale = scale,
            alpha = alpha,
            verticalArchPx = archPx,
            parallaxShiftPx = parallaxPx,
            focalElevation = focal,
            focalSheenBoost = focal * 0.22f
        )
    }

    /**
     * Computes subtle 3D scroll-reactive perspective pitch & depth recession
     * for vertical LazyColumn shelf cards near top/bottom viewport edges.
     */
    fun computeVaultScrollTransform(
        itemCenterPx: Float,
        viewportHeightPx: Float,
        reducedMotion: Boolean = false
    ): VaultScrollTransform {
        val h = viewportHeightPx.coerceAtLeast(1f)
        val center = h * 0.5f
        val norm = ((itemCenterPx - center) / (h * 0.5f)).let {
            if (it.isFinite()) it.coerceIn(-1.2f, 1.2f) else 0f
        }
        if (reducedMotion) {
            return VaultScrollTransform(norm.coerceIn(-1f, 1f), 0f, 1f, 1f)
        }
        val edgeExcess = (abs(norm) - 0.55f).coerceAtLeast(0f) / 0.65f
        val clampedEdge = edgeExcess.coerceIn(0f, 1f)
        val rotX = -sign(norm) * clampedEdge * 9f
        val scale = 1f - clampedEdge * 0.055f
        val alpha = 1f - clampedEdge * 0.22f
        return VaultScrollTransform(
            normalizedEdgeOffset = norm.coerceIn(-1f, 1f),
            rotationXDeg = rotX,
            scale = scale.coerceIn(0.90f, 1f),
            alpha = alpha.coerceIn(0.70f, 1f)
        )
    }

    /**
     * Computes Dual-Leaf Cylindrical 3D book-hinge page turn perspective & fold optics.
     * `dragProgress` in [-1f, 1f]:
     *   negative (`isForwardCurl = true`) = peeling current page left to reveal next section underneath
     *   positive (`isForwardCurl = false`) = pulling previous section leaf from left spine across current page
     */
    fun computePageTurnTransform(
        dragProgress: Float,
        reducedMotion: Boolean = false
    ): PageTurnTransform {
        val p = if (dragProgress.isFinite()) dragProgress.coerceIn(-1f, 1f) else 0f
        val isForward = p <= 0f
        val mag = abs(p)

        if (reducedMotion) {
            return PageTurnTransform(
                clampedProgress = p,
                rotationYDeg = 0f,
                spineCreaseAlpha = 0f,
                castShadowAlpha = mag * 0.18f,
                underPageScale = 1f,
                underPageAlpha = (1f - mag * 0.35f).coerceIn(0.4f, 1f),
                isForwardCurl = isForward,
                foldCrestNormalizedX = 1f - mag,
                foldSpecularAlpha = 0f,
                reversePaperStripWidthFactor = 0f,
                foreEdgeStackReveal = 0f,
                activeStageScale = 1f,
                returningLeafAlpha = if (isForward) 0f else (mag / 0.09f).coerceIn(0f, 1f)
            )
        }

        // Never allow 90 degrees so 3D homogeneous projection matrix never hits singularity
        val rotationY = if (isForward) {
            (p * 82f).coerceIn(-84f, 0f)
        } else {
            // Backward return: previous page leaf swings from -82 deg down toward 0 deg as p goes 0 -> 1
            (-82f * (1f - mag)).coerceIn(-84f, 0f)
        }
        val spineCrease = (mag * 0.68f).coerceIn(0f, 0.68f)
        val archSin = sin(mag * (PI.toFloat() * 0.5f))
        val castShadow = (archSin * 0.46f).coerceIn(0f, 0.48f)
        val underScale = if (isForward) {
            // Forward curl: waiting next page underneath rises smoothly from 0.965 -> 1.0
            (0.965f + 0.035f * mag).coerceIn(0.94f, 1f)
        } else {
            // Backward return: uncovered active page starts at 1.0 at p=0 and recedes smoothly to 0.965
            (1f - 0.035f * mag).coerceIn(0.94f, 1f)
        }
        val underAlpha = if (isForward) {
            (0.62f + 0.38f * mag).coerceIn(0.45f, 1f)
        } else {
            (1f - 0.38f * mag).coerceIn(0.45f, 1f)
        }
        val activeStageScale = if (isForward) 1f else underScale
        val returningLeafAlpha = if (isForward) 0f else (mag / 0.09f).coerceIn(0f, 1f)

        val foldCrestX = if (isForward) {
            (1f - mag * 0.86f).coerceIn(0.08f, 1f)
        } else {
            (0.08f + mag * 0.86f).coerceIn(0.08f, 1f)
        }
        val foldBell = sin(mag * PI.toFloat()).coerceIn(0f, 1f)
        val foldSpec = (foldBell * 0.72f).coerceIn(0f, 0.75f)
        val reverseStrip = (0.045f + 0.115f * foldBell) * (if (mag > 0.01f) 1f else 0f)
        val onsetRamp = (mag / 0.06f).coerceIn(0f, 1f)
        val stackReveal = ((0.35f + 0.65f * foldBell) * onsetRamp).coerceIn(0f, 1f)

        return PageTurnTransform(
            clampedProgress = p,
            rotationYDeg = rotationY,
            spineCreaseAlpha = spineCrease,
            castShadowAlpha = castShadow,
            underPageScale = underScale,
            underPageAlpha = underAlpha,
            isForwardCurl = isForward,
            foldCrestNormalizedX = foldCrestX,
            foldSpecularAlpha = foldSpec,
            reversePaperStripWidthFactor = reverseStrip,
            foreEdgeStackReveal = stackReveal,
            activeStageScale = activeStageScale,
            returningLeafAlpha = returningLeafAlpha
        )
    }

    /**
     * Determines whether a horizontal page-turn gesture should complete or snap back.
     * Returns:
     *  +1 -> advance to NEXT section (swipe left: negative drag / negative velocity)
     *  -1 -> return to PREVIOUS section (swipe right: positive drag / positive velocity)
     *   0 -> snap back to current section
     */
    fun shouldCompletePageTurn(
        dragProgress: Float,
        velocityPxPerSec: Float,
        containerWidthPx: Float,
        distanceThreshold: Float = 0.24f,
        velocityThresholdPxPerSec: Float = 880f
    ): Int {
        val p = if (dragProgress.isFinite()) dragProgress else 0f
        val v = if (velocityPxPerSec.isFinite()) velocityPxPerSec else 0f
        val normalizedVel = if (containerWidthPx > 1f) v / containerWidthPx else 0f

        val passedNext = p <= -distanceThreshold || (p < -0.05f && (v <= -velocityThresholdPxPerSec || normalizedVel <= -1.2f))
        if (passedNext) return 1

        val passedPrev = p >= distanceThreshold || (p > 0.05f && (v >= velocityThresholdPxPerSec || normalizedVel >= 1.2f))
        if (passedPrev) return -1

        return 0
    }

    /**
     * Computes the 3D Book-Unfolding Spatial Portal Transition between Library (0f) and Reader (1f).
     * Note: spring overshoots (>1f or <0f) are safely clamped on alpha and perspective angles.
     */
    fun computePortalTransitionTransform(
        progress: Float,
        reducedMotion: Boolean = false
    ): PortalTransform {
        val raw = if (progress.isFinite()) progress else 0f
        val p = raw.coerceIn(0f, 1f)
        if (reducedMotion) {
            return PortalTransform(
                libraryScale = 1f,
                libraryRotationYDeg = 0f,
                libraryRotationXDeg = 0f,
                libraryAlpha = (1f - p).coerceIn(0f, 1f),
                readerScale = 1f,
                readerRotationYDeg = 0f,
                readerAlpha = p.coerceIn(0f, 1f),
                scrimAlpha = (p * 0.4f).coerceIn(0f, 0.4f),
                spineShadowAlpha = 0f
            )
        }

        // Allow slight spring overshoot on scale/rotation while clamping opacity strictly in [0, 1]
        val springP = raw.coerceIn(-0.08f, 1.08f)
        val libScale = (1f - 0.10f * springP).coerceIn(0.86f, 1.04f)
        val libRotY = (-14f * springP).coerceIn(-20f, 4f)
        val libRotX = (4.5f * springP).coerceIn(-2f, 7f)
        val libAlpha = (1f - p * 1.18f).coerceIn(0f, 1f)

        val unfold = 1f - springP
        val readerScale = (1f - 0.13f * unfold).coerceIn(0.84f, 1.03f)
        val readerRotY = (50f * unfold).coerceIn(-6f, 62f)
        val readerAlpha = ((p - 0.04f) / 0.72f).coerceIn(0f, 1f)
        val scrimAlpha = (p * 0.58f).coerceIn(0f, 0.58f)
        val spineShadow = (sin(p * PI.toFloat()) * 0.44f).coerceIn(0f, 0.46f)

        return PortalTransform(
            libraryScale = libScale,
            libraryRotationYDeg = libRotY,
            libraryRotationXDeg = libRotX,
            libraryAlpha = libAlpha,
            readerScale = readerScale,
            readerRotationYDeg = readerRotY,
            readerAlpha = readerAlpha,
            scrimAlpha = scrimAlpha,
            spineShadowAlpha = spineShadow
        )
    }

    /**
     * Computes the 3D Swinging Hardcover Front-Board & Ivory Flyleaf Portal Layer:
     * Swings across the left spine hinge from `0°` through `-115°`, switching cleanly at the
     * `-90°` silhouette crossing from exterior cover art/foil sheen to a theme-tinted ivory
     * paper flyleaf with spine shadow while fanning a multi-page cream paper-stack edge.
     */
    fun computePortalCoverSwing(
        progress: Float,
        reducedMotion: Boolean = false
    ): PortalCoverSwingTransform {
        if (reducedMotion) {
            return PortalCoverSwingTransform(
                coverRotationYDeg = 0f,
                isShowingFlyleaf = false,
                boardScale = 1f,
                boardAlpha = 0f,
                flyleafSpineShadowAlpha = 0f,
                fannedPagesSpread = 0f,
                fannedPagesAlpha = 0f
            )
        }

        val raw = if (progress.isFinite()) progress else 0f
        val p = raw.coerceIn(0f, 1f)
        val targetAngle = -115f * p
        val isFlyleaf = targetAngle <= -90f

        // Avoid exact -90.0 deg homogeneous projection matrix singularity
        val safeAngle = if (abs(targetAngle + 90f) < 0.55f) {
            if (isFlyleaf) -90.55f else -89.45f
        } else {
            targetAngle
        }

        val entryFade = (p / 0.045f).coerceIn(0f, 1f)
        val exitFade = ((0.985f - p) / 0.165f).coerceIn(0f, 1f)
        val boardAlpha = (entryFade * exitFade).coerceIn(0f, 1f)
        val boardScale = (0.90f + 0.10f * sin(p * (PI.toFloat() * 0.5f))).coerceIn(0.88f, 1.02f)

        val fanArc = sin(p * PI.toFloat()).coerceIn(0f, 1f)
        val flyleafShadow = if (isFlyleaf) {
            (0.28f + 0.50f * exitFade).coerceIn(0f, 0.82f)
        } else {
            0f
        }

        return PortalCoverSwingTransform(
            coverRotationYDeg = safeAngle,
            isShowingFlyleaf = isFlyleaf,
            boardScale = boardScale,
            boardAlpha = boardAlpha,
            flyleafSpineShadowAlpha = flyleafShadow,
            fannedPagesSpread = fanArc,
            fannedPagesAlpha = (fanArc * 0.92f).coerceIn(0f, 0.92f)
        )
    }

    /**
     * Inverse-breathing levitation grounding shadow for the Hero Turntable Plinth:
     * When the book levitates upward (`verticalOffsetFactor < 0`), the plinth shadow shrinks
     * and softens; as the book hovers closer to the glass disc (`verticalOffsetFactor > 0`),
     * the shadow grounds and deepens.
     */
    fun computePlinthLevitationShadow(
        timeSeconds: Float,
        reducedMotion: Boolean = false
    ): PlinthLevitationShadow {
        if (reducedMotion) {
            return PlinthLevitationShadow(
                verticalOffsetFactor = 0f,
                shadowScaleFactor = 1f,
                shadowAlphaFactor = 0.85f
            )
        }
        val t = if (timeSeconds.isFinite()) timeSeconds else 0f
        val wave = sin(t * 1.65f) // -1 = highest levitation apex, +1 = lowest hover near disc
        val heightNorm = ((-wave + 1f) * 0.5f).coerceIn(0f, 1f)
        return PlinthLevitationShadow(
            verticalOffsetFactor = wave,
            shadowScaleFactor = (1.05f - 0.22f * heightNorm).coerceIn(0.75f, 1.10f),
            shadowAlphaFactor = (1.0f - 0.44f * heightNorm).coerceIn(0.45f, 1.0f)
        )
    }

    /**
     * Computes live word count and estimated listening minutes for `QuickReadDialog`.
     */
    fun estimateManuscriptStats(
        text: String,
        wordsPerMinute: Int = 155
    ): ManuscriptStats {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return ManuscriptStats(wordCount = 0, estimatedMinutes = 0)
        var words = 0
        var inWord = false
        for (i in trimmed.indices) {
            val isWs = trimmed[i].isWhitespace()
            if (!isWs && !inWord) {
                words++
                inWord = true
            } else if (isWs) {
                inWord = false
            }
        }
        val safeWpm = max(wordsPerMinute, 60)
        val mins = max(1, ((words + safeWpm / 2) / safeWpm))
        return ManuscriptStats(wordCount = words, estimatedMinutes = mins)
    }

    /**
     * Quantizes narration speed onto crisp 0.05x detents within [0.50x, 2.00x].
     */
    fun quantizeSpeedDetent(
        rawSpeed: Float,
        step: Float = 0.05f,
        minSpeed: Float = 0.50f,
        maxSpeed: Float = 2.00f
    ): Float {
        if (!rawSpeed.isFinite()) return 1.0f
        val safeStep = step.coerceAtLeast(0.01f)
        val clamped = rawSpeed.coerceIn(minSpeed, maxSpeed)
        val ticks = ((clamped - minSpeed) / safeStep).roundToInt()
        return (minSpeed + ticks * safeStep).coerceIn(minSpeed, maxSpeed)
    }

    fun speedToNormalizedFraction(
        speed: Float,
        minSpeed: Float = 0.50f,
        maxSpeed: Float = 2.00f
    ): Float {
        val span = (maxSpeed - minSpeed).coerceAtLeast(0.01f)
        return ((speed - minSpeed) / span).coerceIn(0f, 1f)
    }

    /**
     * Deterministically maps `(title, author)` via 32-bit FNV-1a + Murmur3 avalanche mixing
     * onto one of the 5 collector's vector cover art motifs and geometric parameters.
     */
    fun computeGenerativeCoverSpec(
        title: String,
        author: String
    ): GenerativeCoverSpec {
        val cleanTitle = title.trim().ifBlank { "Untitled Edition" }
        val cleanAuthor = author.trim().ifBlank { "Unknown Author" }
        val key = "${cleanTitle.lowercase()}|${cleanAuthor.lowercase()}"

        // 32-bit FNV-1a followed by Murmur3 finalizer avalanche
        var h = 0x811C9DC5u.toInt()
        for (i in key.indices) {
            h = h xor key[i].code
            h *= 0x01000193
        }
        h = h xor (h ushr 16)
        h *= 0x85EBCA6Bu.toInt()
        h = h xor (h ushr 13)
        h *= 0xC2B2AE35u.toInt()
        h = h xor (h ushr 16)

        val motifs = GenerativeCoverMotif.entries
        val motifIdx = ((h ushr 3) and 0x7FFFFFFF) % motifs.size
        val mixA = (((h ushr 8) and 0xFF) / 255f).coerceIn(0f, 1f)
        val mixB = (((h ushr 16) and 0xFF) / 255f).coerceIn(0f, 1f)
        val phase = (((h ushr 24) and 0xFF) / 255f).coerceIn(0f, 1f)
        val rings = 3 + ((h and 0x7FFFFFFF) % 4)         // 3..6
        val symmetry = 5 + (((h ushr 5) and 0x7FFFFFFF) % 4) // 5..8

        val monogram = extractCollectorMonogram(cleanTitle)
        return GenerativeCoverSpec(
            motif = motifs[motifIdx],
            seedHash = h,
            colorMixA = mixA,
            colorMixB = mixB,
            geometryPhase = phase,
            ringCount = rings,
            symmetryOrder = symmetry,
            monogram = monogram
        )
    }

    private fun extractCollectorMonogram(cleanTitle: String): String {
        val stopWords = setOf("the", "a", "an", "of", "and", "in", "on", "to")
        val rawTokens = cleanTitle.split(Regex("[^A-Za-z0-9]+")).filter { it.isNotEmpty() }
        val significant = rawTokens.filter { it.lowercase() !in stopWords }.ifEmpty { rawTokens }
        if (significant.isEmpty()) return "PH"
        if (significant.size == 1) {
            val word = significant[0].uppercase()
            return if (word.length >= 2) word.substring(0, 2) else "${word}E"
        }
        return "${significant[0][0].uppercaseChar()}${significant[1][0].uppercaseChar()}"
    }
}

fun resolveGenerativeEditionColors(
    spec: GenerativeCoverSpec,
    palette: ReaderPalette
): GenerativeEditionColors {
    val rawPrimary = lerp(palette.playbackAccent, palette.accentSecondary, spec.colorMixA * 0.65f)
    val primary = if (palette.isDark) {
        lerp(rawPrimary, Color(0xFFFFF8EE), 0.24f)
    } else {
        lerp(rawPrimary, palette.text, 0.24f)
    }
    val secondary = lerp(palette.auroraTertiary, palette.auroraSecondary, spec.colorMixB * 0.72f)
    val foil = if (palette.isDark) {
        lerp(palette.foilAccent, Color(0xFFFFE7BA), 0.30f + 0.26f * spec.geometryPhase)
    } else {
        val burnishedBronzeInk = lerp(palette.text, Color(0xFF4A2E08), 0.50f)
        lerp(palette.foilAccent, burnishedBronzeInk, 0.26f + 0.22f * spec.geometryPhase)
    }
    val spine = lerp(
        palette.highlightBg,
        lerp(primary, palette.surfaceAlt, 0.55f),
        0.48f
    )
    return GenerativeEditionColors(
        primaryTint = primary,
        secondaryTint = secondary,
        foilTint = foil,
        spineTint = spine
    )
}

fun resolveGenerativeCoverSurfaceColors(
    colors: GenerativeEditionColors,
    palette: ReaderPalette
): GenerativeCoverSurfaceColors {
    val clothTop = lerp(palette.bg, colors.spineTint, if (palette.isDark) 0.40f else 0.20f)
    val clothMid = lerp(palette.surface, colors.secondaryTint, if (palette.isDark) 0.15f else 0.10f)
    val clothBottom = lerp(palette.surfaceAlt, colors.primaryTint, if (palette.isDark) 0.14f else 0.09f)
    val plateAlpha = if (palette.isDark) 0.86f else 0.94f
    return GenerativeCoverSurfaceColors(
        clothTop = clothTop,
        clothMid = clothMid,
        clothBottom = clothBottom,
        sealSurface = lerp(clothTop, palette.surface, plateAlpha),
        medallionSurface = lerp(clothMid, palette.surface, plateAlpha),
        cartoucheSurface = lerp(clothBottom, palette.surface, plateAlpha)
    )
}

/**
 * Lifecycle-safe device tilt + touch-drag parallax state.
 * Read `tiltX()` and `tiltY()` ONLY inside `graphicsLayer` or `drawWithCache` lambdas!
 */
@Stable
class SpatialParallaxState internal constructor() {
    private val sensorX = mutableFloatStateOf(0f)
    private val sensorY = mutableFloatStateOf(0f)
    private val touchX = mutableFloatStateOf(0f)
    private val touchY = mutableFloatStateOf(0f)

    fun tiltX(): Float = (sensorX.floatValue + touchX.floatValue).coerceIn(-1f, 1f)
    fun tiltY(): Float = (sensorY.floatValue + touchY.floatValue).coerceIn(-1f, 1f)

    internal fun updateSensor(x: Float, y: Float) {
        val clamped = Spatial3DMath.clampTiltVector(x, y, 0.85f)
        sensorX.floatValue = clamped.x
        sensorY.floatValue = clamped.y
    }

    fun updateTouchOrbit(x: Float, y: Float) {
        val clamped = Spatial3DMath.clampTiltVector(x, y, 1f)
        touchX.floatValue = clamped.x
        touchY.floatValue = clamped.y
    }

    internal fun resetSensor() {
        sensorX.floatValue = 0f
        sensorY.floatValue = 0f
    }
}

/**
 * Registers low-overhead `TYPE_GAME_ROTATION_VECTOR` (or `TYPE_ACCELEROMETER` fallback)
 * strictly while `Lifecycle.State.RESUMED` and system animations are enabled.
 * Immediately unregisters on `ON_PAUSE` / `onDispose` for zero background battery drain
 * and zero `Context`/`SensorManager` leaks.
 */
@Composable
fun rememberSpatialParallaxState(enabled: Boolean = true): SpatialParallaxState {
    val state = remember { SpatialParallaxState() }
    val motionScale = LocalSystemMotionScale.current
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val lifecycleOwner = LocalLifecycleOwner.current
    val active = enabled && motionScale > 0f

    DisposableEffect(lifecycleOwner, appContext, active) {
        if (!active) {
            state.resetSensor()
            return@DisposableEffect onDispose { }
        }

        val sensorManager = appContext.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        val rotationSensor = sensorManager?.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
            ?: sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)

        if (sensorManager == null || rotationSensor == null) {
            return@DisposableEffect onDispose { }
        }

        val rotationMatrix = FloatArray(9)
        val orientationAngles = FloatArray(3)
        var baselineX = Float.NaN
        var baselineY = Float.NaN
        var smoothX = 0f
        var smoothY = 0f
        var lastTimestampNs = 0L
        var isRegistered = false

        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                val dt = if (lastTimestampNs == 0L) {
                    0.02f
                } else {
                    ((event.timestamp - lastTimestampNs) * 1e-9f).coerceIn(0.004f, 0.08f)
                }
                lastTimestampNs = event.timestamp

                val rawX: Float
                val rawY: Float
                if (event.sensor.type == Sensor.TYPE_GAME_ROTATION_VECTOR) {
                    SensorManager.getRotationMatrixFromVector(rotationMatrix, event.values)
                    SensorManager.getOrientation(rotationMatrix, orientationAngles)
                    // roll -> X tilt, pitch -> Y tilt
                    rawX = (orientationAngles[2] / 0.45f)
                    rawY = (-orientationAngles[1] / 0.45f)
                } else {
                    // Accelerometer fallback normalized by Earth gravity (~9.81 m/s^2)
                    rawX = (-event.values[0] / 4.8f)
                    rawY = (event.values[1] / 5.5f)
                }

                if (baselineX.isNaN() || baselineY.isNaN()) {
                    baselineX = rawX
                    baselineY = rawY
                } else {
                    // Slow drift adaptation so changing posture re-centers naturally
                    baselineX = Spatial3DMath.lowPassFilter(baselineX, rawX, dt, smoothingRate = 0.35f)
                    baselineY = Spatial3DMath.lowPassFilter(baselineY, rawY, dt, smoothingRate = 0.35f)
                }

                val rel = Spatial3DMath.clampTiltVector(rawX - baselineX, rawY - baselineY, 0.85f)
                smoothX = Spatial3DMath.lowPassFilter(smoothX, rel.x, dt, smoothingRate = 11f)
                smoothY = Spatial3DMath.lowPassFilter(smoothY, rel.y, dt, smoothingRate = 11f)
                state.updateSensor(smoothX, smoothY)
            }

            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit
        }

        fun registerIfNeeded() {
            if (!isRegistered) {
                isRegistered = runCatching {
                    sensorManager.registerListener(listener, rotationSensor, SensorManager.SENSOR_DELAY_UI)
                }.getOrDefault(false)
            }
        }

        fun unregisterIfNeeded() {
            if (isRegistered) {
                runCatching { sensorManager.unregisterListener(listener) }
                isRegistered = false
                lastTimestampNs = 0L
                baselineX = Float.NaN
                baselineY = Float.NaN
            }
        }

        if (lifecycleOwner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) {
            registerIfNeeded()
        }

        val lifecycleObserver = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> registerIfNeeded()
                Lifecycle.Event.ON_PAUSE,
                Lifecycle.Event.ON_STOP,
                Lifecycle.Event.ON_DESTROY -> unregisterIfNeeded()
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(lifecycleObserver)

        onDispose {
            lifecycleOwner.lifecycle.removeObserver(lifecycleObserver)
            unregisterIfNeeded()
        }
    }

    return state
}

@Immutable
data class CoverVisualAsset(
    val bitmap: ImageBitmap,
    val dominantColor: Color,
    val spineColor: Color
)

/**
 * Bounded LRU cache decoding cover art with downsampled `inSampleSize` and extracting
 * dominant ambient glow + spine colors strictly on `Dispatchers.Default`.
 */
object CoverArtPaletteCache {
    private val cache = object : LruCache<String, CoverVisualAsset>(28) {}

    fun getCached(path: String): CoverVisualAsset? = synchronized(cache) { cache.get(path) }

    suspend fun loadOrDecode(file: File, fallbackAccent: Color): CoverVisualAsset? {
        val path = file.absolutePath
        getCached(path)?.let { return it }

        return withContext(Dispatchers.Default) {
            getCached(path)?.let { return@withContext it }
            if (!file.exists()) return@withContext null

            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return@withContext null

            var sampleSize = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / sampleSize > 512) {
                sampleSize *= 2
            }

            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val decoded = BitmapFactory.decodeFile(path, decodeOpts) ?: return@withContext null
            val (dominant, spine) = extractCoverColors(decoded, fallbackAccent)
            val asset = CoverVisualAsset(
                bitmap = decoded.asImageBitmap(),
                dominantColor = dominant,
                spineColor = spine
            )
            synchronized(cache) {
                cache.put(path, asset)
            }
            asset
        }
    }

    private fun extractCoverColors(bitmap: Bitmap, fallback: Color): Pair<Color, Color> {
        val w = bitmap.width
        val h = bitmap.height
        if (w <= 0 || h <= 0) return fallback to fallback.copy(alpha = 0.85f)

        var weightedR = 0f
        var weightedG = 0f
        var weightedB = 0f
        var totalWeight = 0f

        var spineR = 0f
        var spineG = 0f
        var spineB = 0f
        var spineCount = 0

        val steps = 12
        for (iy in 0 until steps) {
            val y = ((iy + 0.5f) * h / steps).toInt().coerceIn(0, h - 1)
            for (ix in 0 until steps) {
                val x = ((ix + 0.5f) * w / steps).toInt().coerceIn(0, w - 1)
                val pixel = bitmap.getPixel(x, y)
                val r = ((pixel shr 16) and 0xFF) / 255f
                val g = ((pixel shr 8) and 0xFF) / 255f
                val b = (pixel and 0xFF) / 255f

                if (ix == 0) {
                    spineR += r
                    spineG += g
                    spineB += b
                    spineCount++
                }

                val maxC = maxOf(r, maxOf(g, b))
                val minC = minOf(r, minOf(g, b))
                val sat = if (maxC > 0.01f) (maxC - minC) / maxC else 0f
                val lum = 0.2126f * r + 0.7152f * g + 0.0722f * b
                // Favor vibrant mid-luminance pixels for the ambient glow
                val lumBell = 1f - abs(lum - 0.52f) * 1.4f
                val weight = (0.15f + sat * 1.85f) * lumBell.coerceAtLeast(0.1f)
                weightedR += r * weight
                weightedG += g * weight
                weightedB += b * weight
                totalWeight += weight
            }
        }

        val dom = if (totalWeight > 0.01f) {
            Color(
                red = (weightedR / totalWeight).coerceIn(0.08f, 0.95f),
                green = (weightedG / totalWeight).coerceIn(0.08f, 0.95f),
                blue = (weightedB / totalWeight).coerceIn(0.08f, 0.95f),
                alpha = 1f
            )
        } else {
            fallback
        }

        val sp = if (spineCount > 0) {
            Color(
                red = ((spineR / spineCount) * 0.78f).coerceIn(0.05f, 0.82f),
                green = ((spineG / spineCount) * 0.78f).coerceIn(0.05f, 0.82f),
                blue = ((spineB / spineCount) * 0.78f).coerceIn(0.05f, 0.82f),
                alpha = 1f
            )
        } else {
            Color(dom.red * 0.65f, dom.green * 0.65f, dom.blue * 0.65f, 1f)
        }

        return dom to sp
    }
}

@Composable
fun rememberCoverVisualAsset(coverFile: File?, fallbackAccent: Color): CoverVisualAsset? {
    val path = coverFile?.absolutePath
    return produceState<CoverVisualAsset?>(
        initialValue = path?.let { CoverArtPaletteCache.getCached(it) },
        key1 = path
    ) {
        if (coverFile == null) {
            value = null
        } else {
            value = CoverArtPaletteCache.loadOrDecode(coverFile, fallbackAccent)
        }
    }.value
}

/**
 * Hit-point-aware Tactile 3D spring press modifier:
 * Captures normalized touch-down coordinates `(nx, ny) in [-1, 1]` relative to element center
 * so touching a corner or edge physically depresses that corner/edge into Z-space, rebounding
 * with a crisp low-bouncy spring on release. Reads state strictly inside `graphicsLayer`!
 */
fun Modifier.tactile3DPress(
    enabled: Boolean = true,
    directionalTiltYDeg: Float = 0f,
    pressPitchXDeg: Float = 8f,
    pressedScale: Float = 0.94f,
    onClick: () -> Unit
): Modifier = composed {
    val scope = rememberCoroutineScope()
    val haptic = LocalHapticFeedback.current
    val motionScale = LocalSystemMotionScale.current
    val latestOnClick by rememberUpdatedState(onClick)
    val pressProgress = remember { Animatable(0f) }
    val hitNormX = remember { mutableFloatStateOf(0f) }
    val hitNormY = remember { mutableFloatStateOf(0f) }

    this
        .graphicsLayer {
            val p = pressProgress.value
            if (p != 0f) {
                val torque = Spatial3DMath.computeCornerTorque(
                    hitNormalizedX = hitNormX.floatValue,
                    hitNormalizedY = hitNormY.floatValue,
                    pressProgress = p,
                    maxPitchXDeg = pressPitchXDeg,
                    maxRollYDeg = (pressPitchXDeg * 1.25f).coerceIn(6f, 14f),
                    directionalTiltYDeg = directionalTiltYDeg,
                    pressedScale = pressedScale,
                    reducedMotion = motionScale == 0f
                )
                scaleX = torque.scale
                scaleY = torque.scale
                if (motionScale > 0f) {
                    cameraDistance = 14f * density
                    rotationX = torque.rotationXDeg
                    rotationY = torque.rotationYDeg
                }
            }
        }
        .pointerInput(enabled) {
            if (!enabled) return@pointerInput
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = true)
                down.consume()
                val w = size.width.toFloat().coerceAtLeast(1f)
                val h = size.height.toFloat().coerceAtLeast(1f)
                hitNormX.floatValue = ((down.position.x / w) * 2f - 1f).coerceIn(-1f, 1f)
                hitNormY.floatValue = ((down.position.y / h) * 2f - 1f).coerceIn(-1f, 1f)

                scope.launch {
                    pressProgress.animateTo(
                        targetValue = 1f,
                        animationSpec = spring(
                            dampingRatio = Spring.DampingRatioNoBouncy,
                            stiffness = Spring.StiffnessHigh
                        )
                    )
                }
                val up = waitForUpOrCancellation()
                scope.launch {
                    pressProgress.animateTo(
                        targetValue = 0f,
                        animationSpec = spring(
                            dampingRatio = Spring.DampingRatioLowBouncy,
                            stiffness = Spring.StiffnessMedium
                        )
                    )
                }
                if (up != null) {
                    up.consume()
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    latestOnClick()
                }
            }
        }
}

/**
 * Spring-choreographed staggered 3D card entrance for bottom sheets and lists.
 * Reads `Animatable` strictly inside `graphicsLayer` — zero layout passes per frame.
 */
fun Modifier.spatialStaggeredEntrance(
    index: Int,
    reducedMotion: Boolean = false
): Modifier = composed {
    val entrance = remember { Animatable(if (reducedMotion) 1f else 0f) }
    LaunchedEffect(reducedMotion) {
        if (reducedMotion) {
            entrance.snapTo(1f)
        } else if (entrance.value < 0.99f) {
            val delayMs = (index.coerceIn(0, 8) * 26L)
            if (delayMs > 0L) delay(delayMs)
            entrance.animateTo(
                targetValue = 1f,
                animationSpec = spring(
                    dampingRatio = 0.76f,
                    stiffness = 340f
                )
            )
        }
    }

    this.graphicsLayer {
        val p = entrance.value
        val inv = (1f - p).coerceAtLeast(-0.12f)
        alpha = p.coerceIn(0f, 1f)
        translationY = inv * 24.dp.toPx()
        if (!reducedMotion) {
            cameraDistance = 14f * density
            rotationX = inv * 10f
            val s = 0.96f + 0.04f * p
            scaleX = s
            scaleY = s
        }
    }
}

/**
 * True 3D Hardcover Book Component (`Book3DCard`).
 *
 * Iteration 2 Upgrades:
 * - Angle-coupled dynamic fore-edge paper thickness, bottom page stack, rear board overhang,
 *   left cylindrical cloth spine wrap & top/bottom woven headband caps
 * - Sharpened French-joint hinge occlusion trough + razor 1dp specular ridge catch-light
 * - 3-Plane inner cover parallax (background cloth/art + debossed vignette, mid-plane metallic
 *   foil border frame, elevated foreground title/emblem plate)
 * - Dual-zone contact occlusion shadow + cover-tinted chromatic ambient caustic halo
 * - Hit-point-aware 3D corner torque on tactile press + museum metallic foil dispersion
 */
@Composable
fun Book3DCard(
    title: String,
    author: String,
    format: DocumentFormat,
    coverFile: File?,
    shaderClock: ShaderTimeSource,
    parallaxState: SpatialParallaxState,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    width: Dp = 128.dp,
    height: Dp = 186.dp,
    enableDragOrbit: Boolean = false,
    onOrbitActiveChange: (Boolean) -> Unit = {},
    externalRotationYProvider: () -> Float = { 0f },
    externalRotationXProvider: () -> Float = { 0f },
    foilIntensityBoostProvider: () -> Float = { 0f }
) {
    val palette = LocalReaderPalette.current
    val motionScale = LocalSystemMotionScale.current
    val reducedMotion = motionScale == 0f
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val latestOnClick by rememberUpdatedState(onClick)
    val latestOnOrbitActive by rememberUpdatedState(onOrbitActiveChange)

    val coverAsset = rememberCoverVisualAsset(coverFile, palette.accent)
    val generativeSpec = remember(title, author) {
        Spatial3DMath.computeGenerativeCoverSpec(title, author)
    }
    val editionColors = remember(generativeSpec, palette) {
        resolveGenerativeEditionColors(generativeSpec, palette)
    }
    val glowColor = coverAsset?.dominantColor ?: editionColors.primaryTint
    val spineColor = coverAsset?.spineColor ?: editionColors.spineTint

    val orbitX = remember { Animatable(0f) } // -1..1 horizontal drag -> rotationY
    val orbitY = remember { Animatable(0f) } // -1..1 vertical drag -> rotationX
    val pressDepth = remember { Animatable(0f) }
    val hitNormX = remember { mutableFloatStateOf(0f) }
    val hitNormY = remember { mutableFloatStateOf(0f) }

    val combinedTiltX: () -> Float = {
        if (reducedMotion) 0f
        else (parallaxState.tiltX() + orbitX.value + (externalRotationYProvider() / 34f)).coerceIn(-1f, 1f)
    }
    val combinedTiltY: () -> Float = {
        if (reducedMotion) 0f
        else (parallaxState.tiltY() + orbitY.value - (externalRotationXProvider() / 28f)).coerceIn(-1f, 1f)
    }

    val orbitModifier = if (enableDragOrbit && !reducedMotion) {
        Modifier.pointerInput(Unit) {
            detectDragGestures(
                onDragStart = {
                    latestOnOrbitActive(true)
                    haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                },
                onDragEnd = {
                    latestOnOrbitActive(false)
                    parallaxState.updateTouchOrbit(0f, 0f)
                    scope.launch {
                        orbitX.animateTo(
                            0f,
                            spring(
                                dampingRatio = Spring.DampingRatioLowBouncy,
                                stiffness = Spring.StiffnessMediumLow
                            )
                        )
                    }
                    scope.launch {
                        orbitY.animateTo(
                            0f,
                            spring(
                                dampingRatio = Spring.DampingRatioLowBouncy,
                                stiffness = Spring.StiffnessMediumLow
                            )
                        )
                    }
                },
                onDragCancel = {
                    latestOnOrbitActive(false)
                    parallaxState.updateTouchOrbit(0f, 0f)
                    scope.launch { orbitX.animateTo(0f, spring()) }
                    scope.launch { orbitY.animateTo(0f, spring()) }
                },
                onDrag = { change, dragAmount ->
                    change.consume()
                    val nx = (orbitX.value + dragAmount.x / (size.width.coerceAtLeast(1) * 0.85f)).coerceIn(-1f, 1f)
                    val ny = (orbitY.value + dragAmount.y / (size.height.coerceAtLeast(1) * 0.85f)).coerceIn(-1f, 1f)
                    parallaxState.updateTouchOrbit(nx * 0.6f, ny * 0.6f)
                    scope.launch { orbitX.snapTo(nx) }
                    scope.launch { orbitY.snapTo(ny) }
                }
            )
        }
    } else {
        Modifier
    }

    Box(
        modifier = modifier
            .size(width = width + 16.dp, height = height + 18.dp)
            .then(orbitModifier)
            .pointerInput(Unit) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = true)
                    down.consume()
                    val w = size.width.toFloat().coerceAtLeast(1f)
                    val h = size.height.toFloat().coerceAtLeast(1f)
                    hitNormX.floatValue = ((down.position.x / w) * 2f - 1f).coerceIn(-1f, 1f)
                    hitNormY.floatValue = ((down.position.y / h) * 2f - 1f).coerceIn(-1f, 1f)

                    scope.launch {
                        pressDepth.animateTo(
                            1f,
                            spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = Spring.StiffnessHigh)
                        )
                    }
                    val up = waitForUpOrCancellation()
                    scope.launch {
                        pressDepth.animateTo(
                            0f,
                            spring(dampingRatio = Spring.DampingRatioLowBouncy, stiffness = Spring.StiffnessMedium)
                        )
                    }
                    if (up != null) {
                        up.consume()
                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        latestOnClick()
                    }
                }
            }
            // Dual-Zone Contact Occlusion + Cover-Tinted Chromatic Ambient Caustic Halo (ZERO allocations!)
            .drawWithCache {
                val cx = size.width * 0.48f
                val cy = size.height * 0.54f
                val contactY = height.toPx() + 4.dp.toPx()
                val ambientRadius = maxOf(size.width, size.height) * 0.74f
                val contactRadius = width.toPx() * 0.62f

                val ambientMatrix = Matrix()
                val contactMatrix = Matrix()

                val ambientHalo = RadialGradient(
                    0f,
                    0f,
                    ambientRadius,
                    intArrayOf(
                        glowColor.copy(alpha = if (palette.isDark) 0.46f else 0.28f).toArgb(),
                        palette.auroraSecondary.copy(alpha = if (palette.isDark) 0.24f else 0.14f).toArgb(),
                        Color.Transparent.toArgb()
                    ),
                    floatArrayOf(0f, 0.52f, 1f),
                    Shader.TileMode.CLAMP
                )
                val contactUmbra = RadialGradient(
                    0f,
                    0f,
                    contactRadius,
                    intArrayOf(
                        Color.Black.copy(alpha = if (palette.isDark) 0.68f else 0.36f).toArgb(),
                        Color.Black.copy(alpha = if (palette.isDark) 0.32f else 0.16f).toArgb(),
                        Color.Transparent.toArgb()
                    ),
                    floatArrayOf(0f, 0.48f, 1f),
                    Shader.TileMode.CLAMP
                )
                val ambientPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = ambientHalo
                }
                val contactPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    shader = contactUmbra
                }

                onDrawBehind {
                    val tx = combinedTiltX()
                    val ty = combinedTiltY()
                    val press = pressDepth.value.coerceIn(0f, 1.2f)
                    val native = drawContext.canvas.nativeCanvas

                    // Zone B: Wider tilt-steered cover-tinted chromatic ambient caustic halo
                    val haloX = cx - tx * 20.dp.toPx()
                    val haloY = cy + (12.dp.toPx() * (1f - press * 0.35f)) - ty * 14.dp.toPx()
                    ambientMatrix.reset()
                    ambientMatrix.setScale(0.95f - press * 0.06f, 1.06f - press * 0.06f)
                    ambientMatrix.postTranslate(haloX, haloY)
                    ambientHalo.setLocalMatrix(ambientMatrix)
                    ambientPaint.alpha = ((1f - press * 0.14f) * 255f).toInt().coerceIn(0, 255)
                    native.drawRect(0f, 0f, size.width, size.height, ambientPaint)

                    // Zone A: Tight dark grounded contact occlusion shadow near spine & resting bottom edge
                    val contactX = (width.toPx() * 0.40f) - tx * 5.dp.toPx()
                    val contactCenterY = contactY - press * 2.5.dp.toPx() - ty * 3.dp.toPx()
                    contactMatrix.reset()
                    contactMatrix.setScale(0.88f - press * 0.08f, 0.30f - press * 0.08f)
                    contactMatrix.postTranslate(contactX, contactCenterY)
                    contactUmbra.setLocalMatrix(contactMatrix)
                    contactPaint.alpha = ((0.82f + press * 0.18f) * 255f).toInt().coerceIn(0, 255)
                    native.drawRect(0f, 0f, size.width, size.height, contactPaint)
                }
            }
            // 3D Hardcover Perspective + Hit-Point Corner Torque Layer
            .graphicsLayer {
                val tx = parallaxState.tiltX() + orbitX.value
                val ty = parallaxState.tiltY() + orbitY.value
                val press = pressDepth.value
                val torque = Spatial3DMath.computeCornerTorque(
                    hitNormalizedX = hitNormX.floatValue,
                    hitNormalizedY = hitNormY.floatValue,
                    pressProgress = press,
                    maxPitchXDeg = 10f,
                    maxRollYDeg = 12.5f,
                    pressedScale = 0.945f,
                    reducedMotion = reducedMotion
                )

                cameraDistance = 14f * density
                transformOrigin = TransformOrigin(0.32f, 0.5f)
                if (!reducedMotion) {
                    val orbitScale = if (enableDragOrbit) 21f else 13f
                    rotationY = (tx * orbitScale + externalRotationYProvider() + torque.rotationYDeg)
                        .coerceIn(-48f, 48f)
                    rotationX = (-ty * (orbitScale * 0.72f) + externalRotationXProvider() + torque.rotationXDeg)
                        .coerceIn(-38f, 38f)
                }
                scaleX = torque.scale
                scaleY = torque.scale
            },
        contentAlignment = Alignment.TopStart
    ) {
        // Layer 1: Angle-Coupled Dynamic Fore-Edge Paper Block, Rear Board Overhang,
        // Left Cloth Spine Cylinder Wrap & Woven Headband Caps (ZERO allocations in onDrawBehind!)
        Box(
            modifier = Modifier
                .fillMaxSize()
                .drawWithCache {
                    val bookW = width.toPx()
                    val bookH = height.toPx()
                    val baseOffsetX = 5.dp.toPx()
                    val baseThicknessX = 8.5.dp.toPx()
                    val baseThicknessY = 7.5.dp.toPx()
                    val maxSpineWrap = 9.dp.toPx()
                    val corner = 10.dp.toPx()

                    val paperMatrix = Matrix()
                    val spineWrapMatrix = Matrix()
                    val workRect = RectF()

                    val paperGrad = LinearGradient(
                        0f,
                        0f,
                        baseThicknessX * 1.8f,
                        bookH,
                        intArrayOf(
                            Color(0xFFF7F2E7).toArgb(),
                            Color(0xFFE1D7C5).toArgb(),
                            Color(0xFFC2B49E).toArgb()
                        ),
                        floatArrayOf(0f, 0.58f, 1f),
                        Shader.TileMode.CLAMP
                    )
                    val paperBlockPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = paperGrad
                    }
                    val overhangShadowPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = Color(0x663B2F22).toArgb()
                    }
                    val pageLinePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = Color(0x5E857765).toArgb()
                        strokeWidth = 1.0f
                    }
                    val backBoardPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = spineColor.copy(alpha = 0.94f).toArgb()
                    }
                    val spineWrapGrad = LinearGradient(
                        0f,
                        0f,
                        maxSpineWrap + 4.dp.toPx(),
                        0f,
                        intArrayOf(
                            Color(0xFF121518).toArgb(),
                            spineColor.toArgb(),
                            glowColor.copy(alpha = 0.85f).toArgb(),
                            spineColor.toArgb()
                        ),
                        floatArrayOf(0f, 0.35f, 0.68f, 1f),
                        Shader.TileMode.CLAMP
                    )
                    val spineWrapPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = spineWrapGrad
                    }
                    val spineFoilBandPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = Color(0x99FFE6B8).toArgb()
                        strokeWidth = 1.2.dp.toPx()
                    }
                    val headbandAccentPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = glowColor.toArgb()
                    }
                    val headbandIvoryPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = Color(0xFFF7F1E3).toArgb()
                    }

                    onDrawBehind {
                        val native = drawContext.canvas.nativeCanvas
                        val geo = Spatial3DMath.computeHardcoverGeometry(
                            tiltX = combinedTiltX(),
                            tiltY = combinedTiltY(),
                            reducedMotion = reducedMotion
                        )
                        val foreW = baseThicknessX * geo.foreEdgeWidthFactor
                        val bottomH = baseThicknessY * geo.bottomEdgeHeightFactor
                        val spineWrapW = maxSpineWrap * geo.spineWrapWidthFactor
                        val overhangLip = 1.8.dp.toPx() * geo.boardOverhangFactor

                        // 1. Rear hardcover board overhang lip
                        workRect.set(
                            baseOffsetX + 2.dp.toPx(),
                            4.dp.toPx(),
                            baseOffsetX + bookW + foreW + overhangLip,
                            bookH + bottomH + 2.2.dp.toPx()
                        )
                        native.drawRoundRect(workRect, corner, corner, backBoardPaint)

                        // 2. Angle-coupled cream paper block
                        paperMatrix.reset()
                        paperMatrix.setTranslate(baseOffsetX + bookW - 3.dp.toPx(), 0f)
                        paperGrad.setLocalMatrix(paperMatrix)
                        workRect.set(
                            baseOffsetX + 3.dp.toPx(),
                            2.5.dp.toPx(),
                            baseOffsetX + bookW + foreW,
                            bookH + bottomH
                        )
                        native.drawRoundRect(workRect, corner * 0.84f, corner * 0.84f, paperBlockPaint)

                        // Front-board lip overhang shadow cast onto the recessed cream paper stack
                        if (foreW > 2f) {
                            val lipShadowW = (2.6.dp.toPx() * geo.boardOverhangFactor).coerceAtMost(foreW * 0.55f)
                            workRect.set(
                                baseOffsetX + bookW - 1.dp.toPx(),
                                4.dp.toPx(),
                                baseOffsetX + bookW + lipShadowW,
                                bookH + bottomH - 2.dp.toPx()
                            )
                            native.drawRoundRect(workRect, 3.dp.toPx(), 3.dp.toPx(), overhangShadowPaint)
                        }

                        // Compressed micro-page striations coupled to dynamic fore-edge width
                        if (foreW > 2.2f) {
                            val rightStart = baseOffsetX + bookW + 0.5.dp.toPx()
                            val rightEnd = baseOffsetX + bookW + foreW - 1.2.dp.toPx()
                            val yStep = (3.8.dp.toPx() * (0.75f + 0.25f * geo.foreEdgeWidthFactor)).coerceAtLeast(2.4.dp.toPx())
                            var y = 8.dp.toPx()
                            while (y < bookH - 5.dp.toPx()) {
                                native.drawLine(rightStart, y, rightEnd, y + 1.4.dp.toPx() * geo.bottomEdgeHeightFactor, pageLinePaint)
                                y += yStep
                            }
                        }
                        if (bottomH > 2.0f) {
                            val xStep = 6.dp.toPx()
                            var x = baseOffsetX + 12.dp.toPx()
                            while (x < baseOffsetX + bookW - 4.dp.toPx()) {
                                native.drawLine(
                                    x,
                                    bookH - 0.5.dp.toPx(),
                                    x + 1.8.dp.toPx() * geo.foreEdgeWidthFactor,
                                    bookH + bottomH - 1.dp.toPx(),
                                    pageLinePaint
                                )
                                x += xStep
                            }
                        }

                        // 3. Dimensional Left Cloth Spine Cylinder Wrap + Top/Bottom Woven Headband Caps
                        if (spineWrapW > 0.8f) {
                            val spineLeft = (baseOffsetX - spineWrapW).coerceAtLeast(0f)
                            val spineRight = baseOffsetX + 3.dp.toPx()
                            spineWrapMatrix.reset()
                            spineWrapMatrix.setTranslate(spineLeft, 0f)
                            spineWrapGrad.setLocalMatrix(spineWrapMatrix)

                            workRect.set(spineLeft, 1.dp.toPx(), spineRight, bookH + bottomH * 0.32f)
                            native.drawRoundRect(workRect, 4.dp.toPx(), 4.dp.toPx(), spineWrapPaint)

                            // Hot-stamped horizontal spine bands
                            val bandAlpha = (geo.spineWrapWidthFactor * 210f).toInt().coerceIn(0, 210)
                            spineFoilBandPaint.alpha = bandAlpha
                            native.drawLine(spineLeft + 1.dp.toPx(), bookH * 0.14f, spineRight - 1.dp.toPx(), bookH * 0.14f, spineFoilBandPaint)
                            native.drawLine(spineLeft + 1.dp.toPx(), bookH * 0.86f, spineRight - 1.dp.toPx(), bookH * 0.86f, spineFoilBandPaint)

                            // Woven headband caps at top and bottom spine-block junction
                            val hbAlpha = (geo.headbandRevealFactor * 240f).toInt().coerceIn(0, 240)
                            headbandAccentPaint.alpha = hbAlpha
                            headbandIvoryPaint.alpha = hbAlpha
                            val hbWidth = (spineWrapW * 0.72f + 2.6.dp.toPx()).coerceAtLeast(3.dp.toPx())
                            val hbHeight = 3.2.dp.toPx()
                            // Top woven headband cap (striped cloth nubs)
                            val hbLeft = spineLeft + 1.dp.toPx()
                            workRect.set(hbLeft, 1.2.dp.toPx(), hbLeft + hbWidth, 1.2.dp.toPx() + hbHeight)
                            native.drawRoundRect(workRect, 1.5.dp.toPx(), 1.5.dp.toPx(), headbandAccentPaint)
                            native.drawRect(hbLeft + hbWidth * 0.35f, 1.2.dp.toPx(), hbLeft + hbWidth * 0.65f, 1.2.dp.toPx() + hbHeight, headbandIvoryPaint)

                            // Bottom woven headband cap
                            val botY = bookH - 1.2.dp.toPx()
                            workRect.set(hbLeft, botY, hbLeft + hbWidth, botY + hbHeight)
                            native.drawRoundRect(workRect, 1.5.dp.toPx(), 1.5.dp.toPx(), headbandAccentPaint)
                            native.drawRect(hbLeft + hbWidth * 0.35f, botY, hbLeft + hbWidth * 0.65f, botY + hbHeight, headbandIvoryPaint)
                        }
                    }
                }
        )

        // Layer 2: Front Hardcover Board with 3-Plane Inner Cover Parallax,
        // Sharpened French-Joint Occlusion Trough + Razor 1dp Specular Ridge & Museum Foil Dispersion
        val coverShape = RoundedCornerShape(topStart = 4.dp, bottomStart = 4.dp, topEnd = 11.dp, bottomEnd = 11.dp)
        val baseFoilIntensity = if (enableDragOrbit) 0.95f else 0.78f
        Box(
            modifier = Modifier
                .padding(start = 5.dp)
                .size(width = width, height = height)
                .clip(coverShape)
                .background(palette.surfaceAlt)
                .holographicFoilSheen(
                    tint = glowColor,
                    timeProvider = shaderClock::timeSeconds,
                    tiltXProvider = combinedTiltX,
                    tiltYProvider = combinedTiltY,
                    intensityProvider = {
                        (baseFoilIntensity + foilIntensityBoostProvider()).coerceIn(0f, 1.15f)
                    }
                )
                .drawWithCache {
                    val w = size.width
                    val h = size.height
                    val spineW = (w * 0.115f).coerceAtLeast(12.dp.toPx())
                    val troughCenter = w * 0.092f
                    val ridgeX = w * 0.109f

                    val spineBevelPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = LinearGradient(
                            0f,
                            0f,
                            spineW,
                            0f,
                            intArrayOf(
                                Color(0x70000000).toArgb(),
                                Color(0x46FFFFFF).toArgb(),
                                Color(0x1EFFFFFF).toArgb(),
                                Color(0x9E000000).toArgb(), // Deep narrow French-joint occlusion trough
                                Color(0x14000000).toArgb(),
                                Color.Transparent.toArgb()
                            ),
                            floatArrayOf(0f, 0.22f, 0.50f, 0.79f, 0.92f, 1f),
                            Shader.TileMode.CLAMP
                        )
                    }
                    val troughCorePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = Color(0x88000000).toArgb()
                        strokeWidth = 1.5.dp.toPx()
                    }
                    val ridgeSpecPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = Color(0xFFFFF8EB).toArgb()
                        strokeWidth = 1.dp.toPx()
                    }
                    val borderPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.1.dp.toPx()
                        color = Color.White.copy(alpha = 0.26f).toArgb()
                    }

                    onDrawWithContent {
                        drawContent()
                        val native = drawContext.canvas.nativeCanvas
                        val geo = Spatial3DMath.computeHardcoverGeometry(
                            tiltX = combinedTiltX(),
                            tiltY = combinedTiltY(),
                            reducedMotion = reducedMotion
                        )
                        // French-joint cylindrical bevel + deep narrow hinge trough + razor 1dp specular ridge
                        native.drawRect(0f, 0f, spineW, h, spineBevelPaint)
                        native.drawLine(troughCenter, 0f, troughCenter, h, troughCorePaint)
                        ridgeSpecPaint.alpha = (geo.frenchJointRidgeAlpha * 235f).toInt().coerceIn(0, 240)
                        native.drawLine(ridgeX, 1.5.dp.toPx(), ridgeX, h - 1.5.dp.toPx(), ridgeSpecPaint)
                        native.drawRoundRect(0.5f, 0.5f, w - 0.5f, h - 0.5f, 10.dp.toPx(), 10.dp.toPx(), borderPaint)
                    }
                }
        ) {
            // Plane 1 (Deep Background Cloth / Generative Collector's Art Plane + Debossed Vignette Frame)
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        val par = Spatial3DMath.computeCoverPlaneParallax(
                            tiltX = combinedTiltX(),
                            tiltY = combinedTiltY(),
                            reducedMotion = reducedMotion
                        )
                        scaleX = 1.055f
                        scaleY = 1.055f
                        translationX = par.backgroundOffsetXFactor * 6.dp.toPx()
                        translationY = par.backgroundOffsetYFactor * 5.dp.toPx()
                    }
                    .then(
                        if (coverAsset == null) {
                            Modifier.drawGenerativeCollectorCover(
                                spec = generativeSpec,
                                palette = palette,
                                colors = editionColors,
                                compact = false
                            )
                        } else {
                            Modifier
                        }
                    )
                    .drawWithCache {
                        val vignettePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            style = android.graphics.Paint.Style.STROKE
                            strokeWidth = 6.dp.toPx()
                            color = Color.Black.copy(alpha = 0.24f).toArgb()
                        }
                        onDrawWithContent {
                            drawContent()
                            // Debossed inner vignette shadow frame
                            drawContext.canvas.nativeCanvas.drawRoundRect(
                                2.dp.toPx(),
                                2.dp.toPx(),
                                size.width - 2.dp.toPx(),
                                size.height - 2.dp.toPx(),
                                8.dp.toPx(),
                                8.dp.toPx(),
                                vignettePaint
                            )
                        }
                    }
            ) {
                if (coverAsset != null) {
                    Image(
                        bitmap = coverAsset.bitmap,
                        contentDescription = title,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize()
                    )
                }
            }

            // Plane 2 (Mid-Plane Metallic Foil Border Frame & Corner Filigree with differential parallax)
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        val par = Spatial3DMath.computeCoverPlaneParallax(
                            tiltX = combinedTiltX(),
                            tiltY = combinedTiltY(),
                            reducedMotion = reducedMotion
                        )
                        translationX = par.foilFrameOffsetXFactor * 6.dp.toPx()
                        translationY = par.foilFrameOffsetYFactor * 5.dp.toPx()
                    }
                    .drawWithCache {
                        val insetLeft = (size.width * 0.135f).coerceAtLeast(16.dp.toPx())
                        val inset = 8.5.dp.toPx()
                        val right = size.width - inset
                        val bottom = size.height - inset
                        val r = 6.dp.toPx()
                        val innerGap = 2.5.dp.toPx()

                        val filigreePath = Path().apply {
                            val arm = 8.dp.toPx()
                            val pad = 4.5.dp.toPx()
                            // Four corner L-scrolls + diamond pips
                            moveTo(insetLeft + pad, inset + pad + arm)
                            lineTo(insetLeft + pad, inset + pad)
                            lineTo(insetLeft + pad + arm, inset + pad)

                            moveTo(right - pad - arm, inset + pad)
                            lineTo(right - pad, inset + pad)
                            lineTo(right - pad, inset + pad + arm)

                            moveTo(insetLeft + pad, bottom - pad - arm)
                            lineTo(insetLeft + pad, bottom - pad)
                            lineTo(insetLeft + pad + arm, bottom - pad)

                            moveTo(right - pad - arm, bottom - pad)
                            lineTo(right - pad, bottom - pad)
                            lineTo(right - pad, bottom - pad - arm)
                        }

                        val outerFoilPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            style = android.graphics.Paint.Style.STROKE
                            strokeWidth = 1.dp.toPx()
                            color = if (coverAsset != null) {
                                Color(0x66FFE8C2).toArgb()
                            } else {
                                editionColors.foilTint.copy(alpha = 0.62f).toArgb()
                            }
                        }
                        val innerFoilPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                            style = android.graphics.Paint.Style.STROKE
                            strokeWidth = 0.75.dp.toPx()
                            color = if (coverAsset != null) {
                                Color(0x40FFF8EB).toArgb()
                            } else {
                                editionColors.foilTint.copy(alpha = 0.36f).toArgb()
                            }
                        }
                        onDrawBehind {
                            val native = drawContext.canvas.nativeCanvas
                            native.drawRoundRect(insetLeft, inset, right, bottom, r, r, outerFoilPaint)
                            native.drawRoundRect(
                                insetLeft + innerGap,
                                inset + innerGap,
                                right - innerGap,
                                bottom - innerGap,
                                r * 0.75f,
                                r * 0.75f,
                                innerFoilPaint
                            )
                            if (coverAsset == null) {
                                native.drawPath(filigreePath, outerFoilPaint)
                            }
                        }
                    }
            )

            // Plane 3 (Elevated Foreground Title / Emblem Plate with highest forward parallax)
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer {
                        val par = Spatial3DMath.computeCoverPlaneParallax(
                            tiltX = combinedTiltX(),
                            tiltY = combinedTiltY(),
                            reducedMotion = reducedMotion
                        )
                        translationX = par.titlePlateOffsetXFactor * 6.2.dp.toPx()
                        translationY = par.titlePlateOffsetYFactor * 5.2.dp.toPx()
                    }
            ) {
                if (coverAsset == null) {
                    ProceduralHardcoverForegroundPlate(
                        title = title,
                        author = author,
                        format = format,
                        accent = glowColor,
                        spec = generativeSpec,
                        foilTint = editionColors.foilTint
                    )
                } else {
                    // Subtle elevated museum format seal on raster cover editions
                    Box(
                        modifier = Modifier
                            .align(Alignment.BottomEnd)
                            .padding(end = 11.dp, bottom = 10.dp)
                            .clip(CircleShape)
                            .background(Color(0xAD0B1115))
                            .border(0.8.dp, Color(0x66FFE8C2), CircleShape)
                            .padding(horizontal = 6.dp, vertical = 2.5.dp)
                    ) {
                        Text(
                            text = format.name,
                            fontSize = 8.sp,
                            fontWeight = FontWeight.Bold,
                            letterSpacing = 1.1.sp,
                            color = Color(0xFFFFF3DC)
                        )
                    }
                }
            }
        }
    }
}

/**
 * 5-Motif Collector's Generative Vector Cover Art Engine:
 * 1. [GenerativeCoverMotif.CELESTIAL_ASTROLABE]
 * 2. [GenerativeCoverMotif.BAUHAUS_CHROMATIC_ARCHES]
 * 3. [GenerativeCoverMotif.BOTANICAL_WAVE_CONTOURS]
 * 4. [GenerativeCoverMotif.PRISMATIC_CRYSTAL_LATTICE]
 * 5. [GenerativeCoverMotif.HORIZON_SOUNDSCAPE]
 *
 * Pre-builds all vector `Path`s, `LinearGradient`s, `RadialGradient`s, and `Paint`s inside
 * `drawWithCache` setup so `onDrawBehind` performs ZERO per-frame allocations or trigonometry!
 */
fun Modifier.drawGenerativeCollectorCover(
    spec: GenerativeCoverSpec,
    palette: ReaderPalette,
    colors: GenerativeEditionColors,
    compact: Boolean = false
): Modifier = this.drawWithCache {
    val w = size.width.coerceAtLeast(8f)
    val h = size.height.coerceAtLeast(8f)
    val boardLeft = if (compact) w * 0.12f else (w * 0.13f).coerceAtLeast(14.dp.toPx())
    val artCx = boardLeft + (w - boardLeft) * 0.50f
    val artCy = h * (if (compact) 0.46f else 0.37f)
    val unitR = minOf(w - boardLeft, h) * (if (compact) 0.38f else 0.34f)

    val coverSurfaces = resolveGenerativeCoverSurfaceColors(colors, palette)
    val clothBaseDark = coverSurfaces.clothTop
    val clothBaseMid = coverSurfaces.clothMid
    val clothBaseBot = coverSurfaces.clothBottom

    val backdropPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        shader = LinearGradient(
            0f,
            0f,
            w,
            h,
            intArrayOf(clothBaseDark.toArgb(), clothBaseMid.toArgb(), clothBaseBot.toArgb()),
            floatArrayOf(0f, 0.54f, 1f),
            Shader.TileMode.CLAMP
        )
    }
    val glowOrbPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(
            artCx,
            artCy,
            unitR * 1.55f,
            intArrayOf(
                colors.primaryTint.copy(alpha = if (palette.isDark) 0.36f else 0.24f).toArgb(),
                colors.secondaryTint.copy(alpha = if (palette.isDark) 0.18f else 0.12f).toArgb(),
                Color.Transparent.toArgb()
            ),
            floatArrayOf(0f, 0.56f, 1f),
            Shader.TileMode.CLAMP
        )
    }

    val fillPathA = Path()
    val fillPathB = Path()
    val strokePathPrimary = Path()
    val strokePathFoil = Path()
    val accentNodesPath = Path()

    val strokeBase = if (compact) 0.85.dp.toPx() else 1.15.dp.toPx()
    val fillPaintA = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.FILL
        color = colors.primaryTint.copy(alpha = if (palette.isDark) 0.28f else 0.22f).toArgb()
    }
    val fillPaintB = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.FILL
        color = colors.secondaryTint.copy(alpha = if (palette.isDark) 0.30f else 0.22f).toArgb()
    }
    val strokePaintPrimary = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.STROKE
        strokeWidth = strokeBase
        strokeCap = android.graphics.Paint.Cap.ROUND
        color = colors.primaryTint.copy(alpha = if (palette.isDark) 0.74f else 0.82f).toArgb()
    }
    val strokePaintFoil = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.STROKE
        strokeWidth = strokeBase * 0.88f
        strokeCap = android.graphics.Paint.Cap.ROUND
        color = colors.foilTint.copy(alpha = if (palette.isDark) 0.82f else 0.86f).toArgb()
    }
    val nodeFillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.FILL
        color = colors.foilTint.copy(alpha = if (palette.isDark) 0.90f else 0.94f).toArgb()
    }

    val phaseAngle = spec.geometryPhase * (2f * PI.toFloat())

    when (spec.motif) {
        GenerativeCoverMotif.CELESTIAL_ASTROLABE -> {
            // Outer armillary rings + ecliptic offset orbits + 8-point compass rose + constellation stars
            val outerR = unitR * 0.96f
            val midR = unitR * 0.68f
            val innerR = unitR * 0.38f
            strokePathFoil.addCircle(artCx, artCy, outerR, Path.Direction.CW)
            strokePathPrimary.addCircle(artCx, artCy, midR, Path.Direction.CW)
            strokePathFoil.addCircle(artCx, artCy, innerR, Path.Direction.CW)

            // Offset ecliptic orbital ring & translucent lunar disc
            val offX = cos(phaseAngle) * unitR * 0.18f
            val offY = sin(phaseAngle) * unitR * 0.16f
            strokePathPrimary.addOval(
                RectF(artCx - outerR * 0.86f, artCy - midR * 0.62f, artCx + outerR * 0.86f, artCy + midR * 0.62f),
                Path.Direction.CW
            )
            fillPathA.addCircle(artCx + offX, artCy + offY, innerR * 0.82f, Path.Direction.CW)
            fillPathB.addCircle(artCx - offX * 1.4f, artCy - offY * 1.2f, innerR * 0.44f, Path.Direction.CW)

            // Engraved degree bezel ticks
            val tickCount = if (compact) 12 else 24
            for (i in 0 until tickCount) {
                val a = (i.toFloat() / tickCount) * 2f * PI.toFloat()
                val r0 = if (i % 3 == 0) outerR * 0.86f else outerR * 0.91f
                strokePathFoil.moveTo(artCx + cos(a) * r0, artCy + sin(a) * r0)
                strokePathFoil.lineTo(artCx + cos(a) * outerR, artCy + sin(a) * outerR)
            }

            // Central 8-point compass star rose
            val starPoints = 8
            for (i in 0 until starPoints * 2) {
                val a = phaseAngle * 0.25f + i * (PI.toFloat() / starPoints)
                val rad = if (i % 2 == 0) midR * 0.88f else innerR * 0.30f
                val px = artCx + cos(a) * rad
                val py = artCy + sin(a) * rad
                if (i == 0) strokePathFoil.moveTo(px, py) else strokePathFoil.lineTo(px, py)
            }
            strokePathFoil.close()

            // Axis crosshairs & orbital node jewels
            strokePathPrimary.moveTo(artCx - outerR * 1.12f, artCy)
            strokePathPrimary.lineTo(artCx + outerR * 1.12f, artCy)
            strokePathPrimary.moveTo(artCx, artCy - outerR * 1.12f)
            strokePathPrimary.lineTo(artCx, artCy + outerR * 1.12f)

            val nodeR = if (compact) 1.5.dp.toPx() else 2.2.dp.toPx()
            for (i in 0 until spec.ringCount) {
                val a = phaseAngle + i * (2f * PI.toFloat() / spec.ringCount)
                val rad = midR + (i % 2) * (outerR - midR) * 0.5f
                accentNodesPath.addCircle(artCx + cos(a) * rad, artCy + sin(a) * rad, nodeR, Path.Direction.CW)
            }
        }

        GenerativeCoverMotif.BAUHAUS_CHROMATIC_ARCHES -> {
            // Mid-century architectural arches, cathedral monolith, constructivist diagonal & solar orb
            val archW = unitR * 1.55f
            val archBaseY = artCy + unitR * 0.95f
            val archTopY = artCy - unitR * 0.78f
            fillPathA.addRoundRect(
                RectF(artCx - archW * 0.5f, archTopY, artCx + archW * 0.5f, archBaseY),
                floatArrayOf(archW * 0.5f, archW * 0.5f, archW * 0.5f, archW * 0.5f, 0f, 0f, 0f, 0f),
                Path.Direction.CW
            )
            val innerW = archW * 0.64f
            fillPathB.addRoundRect(
                RectF(artCx - innerW * 0.36f, archTopY + unitR * 0.32f, artCx + innerW * 0.64f, archBaseY + unitR * 0.25f),
                floatArrayOf(innerW * 0.5f, innerW * 0.5f, innerW * 0.5f, innerW * 0.5f, 0f, 0f, 0f, 0f),
                Path.Direction.CW
            )

            // Concentric stepped Bauhaus wireframe arches
            for (step in 0 until 3) {
                val inset = step * unitR * 0.18f
                val rw = (archW - inset * 2f).coerceAtLeast(8f)
                strokePathPrimary.addRoundRect(
                    RectF(artCx - rw * 0.5f, archTopY + inset, artCx + rw * 0.5f, archBaseY),
                    floatArrayOf(rw * 0.5f, rw * 0.5f, rw * 0.5f, rw * 0.5f, 0f, 0f, 0f, 0f),
                    Path.Direction.CW
                )
            }

            // Constructivist golden sun disc & drafting diagonals
            val sunX = artCx + (spec.colorMixA - 0.5f) * unitR * 0.55f
            val sunY = archTopY + unitR * 0.42f
            val sunR = unitR * 0.28f
            accentNodesPath.addCircle(sunX, sunY, sunR, Path.Direction.CW)
            strokePathFoil.addCircle(sunX, sunY, sunR * 1.38f, Path.Direction.CW)
            strokePathFoil.moveTo(boardLeft + 6.dp.toPx(), archBaseY - unitR * 0.2f)
            strokePathFoil.lineTo(w - 6.dp.toPx(), archTopY + unitR * 0.15f)
            strokePathFoil.moveTo(artCx, archTopY - unitR * 0.22f)
            strokePathFoil.lineTo(artCx, h * 0.88f)
        }

        GenerativeCoverMotif.BOTANICAL_WAVE_CONTOURS -> {
            // Flowing topographic cubic-Bezier contour waves + symmetrical gilded botanical fronds
            val waveCount = if (compact) 4 else (spec.ringCount + 2)
            for (i in 0 until waveCount) {
                val frac = i.toFloat() / (waveCount - 1).coerceAtLeast(1)
                val baseY = h * (0.16f + 0.58f * frac)
                val amp = unitR * (0.24f + 0.18f * sin(phaseAngle + i * 0.8f))
                strokePathPrimary.moveTo(boardLeft, baseY)
                strokePathPrimary.cubicTo(
                    boardLeft + (w - boardLeft) * 0.32f,
                    baseY - amp,
                    boardLeft + (w - boardLeft) * 0.68f,
                    baseY + amp,
                    w,
                    baseY - amp * 0.35f
                )
            }

            // Symmetrical botanical stem & paired leaf petals along the cover axis
            val stemTop = artCy - unitR * 0.92f
            val stemBot = artCy + unitR * 1.05f
            strokePathFoil.moveTo(artCx, stemBot)
            strokePathFoil.lineTo(artCx, stemTop)

            val leafPairs = if (compact) 3 else 4
            val nodeR = if (compact) 1.3.dp.toPx() else 2.0.dp.toPx()
            for (p in 0 until leafPairs) {
                val lf = (p + 0.5f) / leafPairs
                val ly = stemBot - (stemBot - stemTop) * (0.18f + 0.72f * lf)
                val span = unitR * (0.78f - 0.38f * lf)
                val lift = unitR * 0.34f
                val targetFill = if (p % 2 == 0) fillPathA else fillPathB

                // Left petal
                targetFill.moveTo(artCx, ly)
                targetFill.cubicTo(artCx - span * 0.55f, ly - lift, artCx - span, ly - lift * 0.45f, artCx - span, ly - lift * 0.85f)
                targetFill.cubicTo(artCx - span * 0.45f, ly - lift * 0.1f, artCx - span * 0.35f, ly + lift * 0.15f, artCx, ly)

                // Right petal
                targetFill.moveTo(artCx, ly)
                targetFill.cubicTo(artCx + span * 0.55f, ly - lift, artCx + span, ly - lift * 0.45f, artCx + span, ly - lift * 0.85f)
                targetFill.cubicTo(artCx + span * 0.45f, ly - lift * 0.1f, artCx + span * 0.35f, ly + lift * 0.15f, artCx, ly)

                strokePathFoil.moveTo(artCx - span, ly - lift * 0.85f)
                strokePathFoil.quadTo(artCx, ly + lift * 0.1f, artCx + span, ly - lift * 0.85f)
                accentNodesPath.addCircle(artCx - span, ly - lift * 0.85f, nodeR, Path.Direction.CW)
                accentNodesPath.addCircle(artCx + span, ly - lift * 0.85f, nodeR, Path.Direction.CW)
            }
            accentNodesPath.addCircle(artCx, stemTop, nodeR * 1.4f, Path.Direction.CW)
        }

        GenerativeCoverMotif.PRISMATIC_CRYSTAL_LATTICE -> {
            // Sacred-geometry faceted polyhedron crystal with internal refraction triangles
            val sides = spec.symmetryOrder.coerceIn(5, 8)
            val outerR = unitR * 0.98f
            val midR = unitR * 0.62f
            val apexYOffset = -unitR * 0.12f

            for (i in 0 until sides) {
                val a0 = phaseAngle + i * (2f * PI.toFloat() / sides)
                val a1 = phaseAngle + (i + 1) * (2f * PI.toFloat() / sides)
                val x0 = artCx + cos(a0) * outerR
                val y0 = artCy + sin(a0) * outerR * 1.12f
                val x1 = artCx + cos(a1) * outerR
                val y1 = artCy + sin(a1) * outerR * 1.12f

                val mx = artCx + cos((a0 + a1) * 0.5f) * midR
                val my = artCy + apexYOffset + sin((a0 + a1) * 0.5f) * midR * 1.08f

                if (i % 2 == 0) {
                    fillPathA.moveTo(artCx, artCy + apexYOffset)
                    fillPathA.lineTo(x0, y0)
                    fillPathA.lineTo(mx, my)
                    fillPathA.close()
                } else {
                    fillPathB.moveTo(artCx, artCy + apexYOffset)
                    fillPathB.lineTo(x0, y0)
                    fillPathB.lineTo(x1, y1)
                    fillPathB.close()
                }

                // Outer polygon edge + radial crystal facet struts
                strokePathFoil.moveTo(x0, y0)
                strokePathFoil.lineTo(x1, y1)
                strokePathPrimary.moveTo(artCx, artCy + apexYOffset)
                strokePathPrimary.lineTo(x0, y0)
                strokePathPrimary.moveTo(x0, y0)
                strokePathPrimary.lineTo(mx, my)
                strokePathPrimary.lineTo(x1, y1)

                val nodeR = if (compact) 1.4.dp.toPx() else 2.1.dp.toPx()
                accentNodesPath.addCircle(x0, y0, nodeR, Path.Direction.CW)
            }
            // Framing elongated diamond halo
            strokePathFoil.moveTo(artCx, artCy - outerR * 1.30f)
            strokePathFoil.lineTo(artCx + outerR * 1.06f, artCy)
            strokePathFoil.lineTo(artCx, artCy + outerR * 1.30f)
            strokePathFoil.lineTo(artCx - outerR * 1.06f, artCy)
            strokePathFoil.close()
        }

        GenerativeCoverMotif.HORIZON_SOUNDSCAPE -> {
            // Rising solar/lunar orb, radial zenith sunbeams, layered mountain ridges & water reflections
            val horizonY = artCy + unitR * 0.34f
            val sunR = unitR * 0.56f
            val sunCx = artCx + (spec.colorMixB - 0.5f) * unitR * 0.32f
            val sunCy = horizonY - sunR * 0.22f

            fillPathA.addCircle(sunCx, sunCy, sunR, Path.Direction.CW)
            strokePathFoil.addCircle(sunCx, sunCy, sunR * 1.24f, Path.Direction.CW)

            // Radial zenith acoustic rays above horizon
            val rayCount = if (compact) 7 else 11
            for (i in 0 until rayCount) {
                val a = PI.toFloat() + (i + 0.5f) * (PI.toFloat() / rayCount)
                val r0 = sunR * 1.34f
                val r1 = sunR * (1.72f + 0.25f * (i % 2))
                strokePathFoil.moveTo(sunCx + cos(a) * r0, sunCy + sin(a) * r0)
                strokePathFoil.lineTo(sunCx + cos(a) * r1, sunCy + sin(a) * r1)
            }

            // Layered Bezier mountain / dune horizons
            val spanW = w - boardLeft
            fillPathB.moveTo(boardLeft, horizonY + unitR * 0.65f)
            fillPathB.lineTo(boardLeft, horizonY + unitR * 0.08f)
            fillPathB.cubicTo(
                boardLeft + spanW * 0.28f,
                horizonY - unitR * 0.42f,
                boardLeft + spanW * 0.58f,
                horizonY + unitR * 0.18f,
                w,
                horizonY - unitR * 0.26f
            )
            fillPathB.lineTo(w, horizonY + unitR * 0.65f)
            fillPathB.close()

            for (ridge in 0 until 3) {
                val ry = horizonY + ridge * unitR * 0.22f
                val crest = unitR * (0.30f - ridge * 0.07f) * (if (ridge % 2 == 0) 1f else -1f)
                strokePathPrimary.moveTo(boardLeft, ry)
                strokePathPrimary.cubicTo(
                    boardLeft + spanW * 0.34f,
                    ry - crest,
                    boardLeft + spanW * 0.66f,
                    ry + crest * 0.8f,
                    w,
                    ry - crest * 0.4f
                )
            }

            // Shimmering water reflection bars below horizon
            val reflCount = if (compact) 3 else 5
            for (r in 0 until reflCount) {
                val ry = horizonY + unitR * (0.20f + r * 0.16f)
                val halfSpan = sunR * (0.92f - r * 0.14f).coerceAtLeast(0.2f)
                strokePathFoil.moveTo(sunCx - halfSpan, ry)
                strokePathFoil.lineTo(sunCx + halfSpan, ry)
            }
        }
    }

    onDrawBehind {
        val native = drawContext.canvas.nativeCanvas
        native.drawRect(0f, 0f, w, h, backdropPaint)
        native.drawRect(0f, 0f, w, h, glowOrbPaint)
        native.drawPath(fillPathA, fillPaintA)
        native.drawPath(fillPathB, fillPaintB)
        native.drawPath(strokePathPrimary, strokePaintPrimary)
        native.drawPath(strokePathFoil, strokePaintFoil)
        native.drawPath(accentNodesPath, nodeFillPaint)
    }
}

@Composable
internal fun ProceduralHardcoverForegroundPlate(
    title: String,
    author: String,
    format: DocumentFormat,
    accent: Color,
    spec: GenerativeCoverSpec = remember(title, author) {
        Spatial3DMath.computeGenerativeCoverSpec(title, author)
    },
    foilTint: Color = LocalReaderPalette.current.foilAccent
) {
    val palette = LocalReaderPalette.current
    val plateAlpha = if (palette.isDark) 0.86f else 0.94f
    val motifRubric = remember(accent, palette.isDark, palette.text) {
        if (palette.isDark) {
            lerp(accent, Color(0xFFFFF8EE), 0.12f)
        } else {
            lerp(accent, palette.text, 0.18f)
        }
    }
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(start = 21.dp, end = 12.dp, top = 13.dp, bottom = 13.dp),
        verticalArrangement = Arrangement.SpaceBetween
    ) {
        // Top Collector's Row: Format Seal + Hot-Stamped Monogram Medallion
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Row(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(palette.surface.copy(alpha = plateAlpha))
                    .border(0.8.dp, foilTint.copy(alpha = if (palette.isDark) 0.58f else 0.68f), CircleShape)
                    .padding(horizontal = 6.dp, vertical = 3.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(3.5.dp)
            ) {
                Icon(
                    imageVector = when (format) {
                        DocumentFormat.EPUB -> Icons.Rounded.AutoStories
                        DocumentFormat.PDF -> Icons.Rounded.PictureAsPdf
                        DocumentFormat.TEXT -> Icons.Rounded.Description
                    },
                    contentDescription = null,
                    tint = motifRubric,
                    modifier = Modifier.size(11.dp)
                )
                Text(
                    text = format.name,
                    fontSize = 7.5.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = 0.9.sp,
                    color = foilTint
                )
            }

            Box(
                modifier = Modifier
                    .size(23.dp)
                    .clip(CircleShape)
                    .background(palette.surface.copy(alpha = plateAlpha))
                    .border(0.8.dp, foilTint.copy(alpha = if (palette.isDark) 0.62f else 0.72f), CircleShape),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = spec.monogram,
                    fontFamily = FontFamily.Serif,
                    fontSize = 8.5.sp,
                    fontWeight = FontWeight.Bold,
                    color = foilTint
                )
            }
        }

        // Bottom Collector's Title Cartouche Plate
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(9.dp))
                .background(palette.surface.copy(alpha = plateAlpha))
                .border(0.9.dp, foilTint.copy(alpha = if (palette.isDark) 0.48f else 0.62f), RoundedCornerShape(9.dp))
                .padding(horizontal = 8.dp, vertical = 6.5.dp)
        ) {
            Text(
                text = spec.motif.badgeLabel,
                fontSize = 7.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 1.3.sp,
                color = motifRubric,
                maxLines = 1
            )
            Spacer(Modifier.height(1.5.dp))
            Text(
                text = title.ifBlank { "Untitled Edition" },
                fontFamily = FontFamily.Serif,
                fontWeight = FontWeight.Bold,
                fontSize = 12.sp,
                lineHeight = 14.8.sp,
                color = palette.text,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis
            )
            if (author.isNotBlank() && author != "Unknown Author") {
                Spacer(Modifier.height(2.5.dp))
                Text(
                    text = author,
                    fontSize = 9.sp,
                    color = palette.textMuted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

/**
 * Complete procedural hardcover jacket reusable by the 3D Swinging Portal Cover Leaf.
 */
@Composable
internal fun ProceduralHardcoverJacket(
    title: String,
    author: String,
    format: DocumentFormat,
    accent: Color,
    spineColor: Color
) {
    val palette = LocalReaderPalette.current
    val spec = remember(title, author) {
        Spatial3DMath.computeGenerativeCoverSpec(title, author)
    }
    val editionColors = remember(spec, palette, accent, spineColor) {
        val tonedPrimary = if (palette.isDark) {
            lerp(accent, Color(0xFFFFF8EE), 0.20f)
        } else {
            lerp(accent, palette.text, 0.22f)
        }
        resolveGenerativeEditionColors(spec, palette).copy(
            primaryTint = tonedPrimary,
            spineTint = spineColor
        )
    }
    Box(
        modifier = Modifier
            .fillMaxSize()
            .drawGenerativeCollectorCover(
                spec = spec,
                palette = palette,
                colors = editionColors,
                compact = false
            )
            .drawWithCache {
                val foilFramePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                    style = android.graphics.Paint.Style.STROKE
                    strokeWidth = 1.1.dp.toPx()
                    color = editionColors.foilTint.copy(alpha = 0.56f).toArgb()
                }
                onDrawBehind {
                    val native = drawContext.canvas.nativeCanvas
                    val insetLeft = (size.width * 0.13f).coerceAtLeast(18.dp.toPx())
                    val inset = 10.dp.toPx()
                    native.drawRoundRect(
                        insetLeft,
                        inset,
                        size.width - inset,
                        size.height - inset,
                        8.dp.toPx(),
                        8.dp.toPx(),
                        foilFramePaint
                    )
                }
            }
    ) {
        ProceduralHardcoverForegroundPlate(
            title = title,
            author = author,
            format = format,
            accent = editionColors.primaryTint,
            spec = spec,
            foilTint = editionColors.foilTint
        )
    }
}
