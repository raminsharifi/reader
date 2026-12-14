package com.phonon.reader.ui.shaders

import android.content.ContentResolver
import android.database.ContentObserver
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.RuntimeShader
import android.graphics.Shader
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.annotation.RequiresApi
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.phonon.reader.ui.motion.Spatial3DMath
import com.phonon.reader.ui.theme.ReaderPalette
import kotlinx.coroutines.delay
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin

/**
 * Root-hoisted composition local for system animator duration scale so per-item
 * 3D cards and tactile controls never register per-node `ContentObserver`s via Binder IPC.
 */
val LocalSystemMotionScale = compositionLocalOf { 1f }

/**
 * Pure helper for normalizing Android's global animator duration scale.
 * Returns 0f when reduced motion / animations disabled is active.
 */
fun resolveReducedMotionScale(systemAnimatorDurationScale: Float): Float {
    if (!systemAnimatorDurationScale.isFinite() || systemAnimatorDurationScale <= 0.01f) {
        return 0f
    }
    return systemAnimatorDurationScale.coerceIn(0.25f, 4.0f)
}

/**
 * Two-Tier Adaptive Frame Clock cadence modes:
 * - [SUSPENDED]: 0 fps (backgrounded, Reduce Motion, or calm static reading with speech stopped).
 * - [AMBIENT_30FPS]: Ultra-efficient ~30fps (`frameIntervalNanos = 33_333_333L` / `delay(33L)`)
 *   keeping the studio nebula, constellation motes, hero levitation, and ambient sheets visibly alive.
 * - [FULL_RATE]: Native 60/120fps (`frameIntervalNanos = 0L`) during active transitions, gestures,
 *   active/buffering speech, 620ms post-pause ring-down, OCR, model test/install, or WAV export.
 */
enum class ShaderClockMode(val frameIntervalNanos: Long) {
    SUSPENDED(Long.MAX_VALUE),
    AMBIENT_30FPS(33_333_333L),
    FULL_RATE(0L)
}

/**
 * Pure, JVM-unit-testable Two-Tier Adaptive Clock Mode solver.
 */
fun resolveAdaptiveClockMode(
    isResumed: Boolean,
    motionScale: Float,
    isFullRateRequested: Boolean,
    isAmbientArtVisible: Boolean
): ShaderClockMode {
    if (!isResumed || resolveReducedMotionScale(motionScale) == 0f) {
        return ShaderClockMode.SUSPENDED
    }
    return when {
        isFullRateRequested -> ShaderClockMode.FULL_RATE
        isAmbientArtVisible -> ShaderClockMode.AMBIENT_30FPS
        else -> ShaderClockMode.SUSPENDED
    }
}

/**
 * Observes Android system `Settings.Global.ANIMATOR_DURATION_SCALE` live so
 * reduced-motion accessibility changes take effect immediately without restart.
 */
@Composable
fun rememberSystemMotionScale(): Float {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }

    fun readScale(resolver: ContentResolver): Float {
        val raw = runCatching {
            Settings.Global.getFloat(resolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
        }.getOrDefault(1f)
        return resolveReducedMotionScale(raw)
    }

    var scale by remember { mutableFloatStateOf(readScale(appContext.contentResolver)) }

    DisposableEffect(appContext) {
        val resolver = appContext.contentResolver
        scale = readScale(resolver)
        val uri = Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE)
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) {
                scale = readScale(resolver)
            }
        }
        if (uri != null) {
            runCatching { resolver.registerContentObserver(uri, false, observer) }
        }
        onDispose {
            runCatching { resolver.unregisterContentObserver(observer) }
        }
    }
    return scale
}

/**
 * Frame-time source read ONLY inside `drawWithCache` / `graphicsLayer` lambdas
 * so continuous shader & wave animations trigger zero Compose recompositions.
 */
@Stable
class ShaderTimeSource internal constructor(initialSeconds: Float = 0f) {
    private val clockState = mutableFloatStateOf(initialSeconds)

    /** Read strictly inside draw/layer phases, never in @Composable bodies. */
    fun timeSeconds(): Float = clockState.floatValue

    internal fun advance(deltaSeconds: Float) {
        // Wrap smoothly after 2 hours to retain full FP32 sin/cos precision.
        val next = clockState.floatValue + deltaSeconds
        clockState.floatValue = if (next > 7200f) next - 7200f else next
    }
}

/**
 * Lifecycle- and reduced-motion-gated Two-Tier Adaptive Frame Clock.
 * - Escalates immediately to 60/120fps ([ShaderClockMode.FULL_RATE]) for interactions, transitions & speech.
 * - Paces gently at ~30fps ([ShaderClockMode.AMBIENT_30FPS]) via `delay(33L)` + `withFrameNanos` for ambient art.
 * - Suspends completely to 0 fps ([ShaderClockMode.SUSPENDED]) when backgrounded, Reduce Motion, or idle reading.
 */
@Composable
fun rememberPhononShaderClock(
    mode: ShaderClockMode,
    speedMultiplier: Float = 1f
): ShaderTimeSource {
    val source = remember { ShaderTimeSource() }
    val lastNanosHolder = remember { LongArray(1) { -1L } }
    val motionScale = LocalSystemMotionScale.current
    val lifecycleOwner = LocalLifecycleOwner.current
    var isResumed by remember {
        mutableStateOf(lifecycleOwner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
    }

    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, _ ->
            val resumedNow = lifecycleOwner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
            if (!resumedNow) {
                lastNanosHolder[0] = -1L
            }
            isResumed = resumedNow
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    val effectiveMode = resolveAdaptiveClockMode(
        isResumed = isResumed,
        motionScale = motionScale,
        isFullRateRequested = mode == ShaderClockMode.FULL_RATE,
        isAmbientArtVisible = mode == ShaderClockMode.AMBIENT_30FPS
    )

    if (effectiveMode == ShaderClockMode.SUSPENDED) {
        SideEffect {
            lastNanosHolder[0] = -1L
        }
    } else {
        LaunchedEffect(lifecycleOwner, effectiveMode, speedMultiplier) {
            lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
                val intervalMs = if (effectiveMode.frameIntervalNanos > 0L) {
                    (effectiveMode.frameIntervalNanos / 1_000_000L).coerceAtLeast(16L)
                } else {
                    0L
                }
                while (true) {
                    withFrameNanos { frameNanos ->
                        val prev = lastNanosHolder[0]
                        if (prev >= 0L) {
                            // Clamp dt to 65ms so 30fps ambient pacing and resume pauses stay silky smooth.
                            val rawDt = ((frameNanos - prev) * 1e-9f).coerceIn(0f, 0.065f)
                            source.advance(rawDt * speedMultiplier)
                        }
                        lastNanosHolder[0] = frameNanos
                    }
                    if (intervalMs > 0L) {
                        delay(intervalMs)
                    }
                }
            }
        }
    }

    return source
}

/**
 * Convenience boolean overload mapping `active = true` to [ShaderClockMode.FULL_RATE]
 * and `active = false` to [ShaderClockMode.SUSPENDED].
 */
@Composable
fun rememberPhononShaderClock(
    active: Boolean = true,
    speedMultiplier: Float = 1f
): ShaderTimeSource = rememberPhononShaderClock(
    mode = if (active) ShaderClockMode.FULL_RATE else ShaderClockMode.SUSPENDED,
    speedMultiplier = speedMultiplier
)

/**
 * Zero-recomposition draw-phase speech prosody envelope combining asymmetrical
 * syllabic bursts, phrase-level breathing swells, smooth vocal attack, and a
 * graceful 600ms post-pause acoustic ring-down decay.
 *
 * Read `energy()` strictly inside `drawWithCache` / `drawBehind` / `graphicsLayer`!
 */
@Stable
class SpeechProsodyEnvelope internal constructor(
    private val clock: ShaderTimeSource
) {
    private val speakingFlag = mutableStateOf(false)
    private val bufferingFlag = mutableStateOf(false)
    private val reducedMotionFlag = mutableStateOf(false)
    private val speedState = mutableFloatStateOf(1.0f)
    private val speakStartSec = mutableFloatStateOf(-10f)
    private val pauseStartSec = mutableFloatStateOf(-10f)
    internal var isRingingDown by mutableStateOf(false)

    internal fun syncDiscreteState(
        isSpeaking: Boolean,
        isBuffering: Boolean,
        speed: Float,
        reducedMotion: Boolean
    ) {
        val wasSpeaking = speakingFlag.value
        if (!wasSpeaking && isSpeaking) {
            speakStartSec.floatValue = clock.timeSeconds()
        } else if (wasSpeaking && !isSpeaking) {
            pauseStartSec.floatValue = clock.timeSeconds()
        }
        speakingFlag.value = isSpeaking
        bufferingFlag.value = isBuffering
        speedState.floatValue = speed.coerceIn(0.5f, 2.0f)
        reducedMotionFlag.value = reducedMotion
    }

    /** Zero-allocation draw-phase vocal energy sample in [0f, 1f]. */
    fun energy(): Float = sampleEnergy(clock.timeSeconds())

    /** Zero-allocation draw-phase vocal energy sample at [nowSeconds] in [0f, 1f]. */
    fun sampleEnergy(nowSeconds: Float = clock.timeSeconds()): Float {
        val dtSpeak = elapsedClockSeconds(speakStartSec.floatValue, nowSeconds)
        val dtPause = if (pauseStartSec.floatValue < 0f) {
            10f
        } else {
            elapsedClockSeconds(pauseStartSec.floatValue, nowSeconds)
        }
        return Spatial3DMath.computeProsodyEnergy(
            timeSeconds = nowSeconds,
            isSpeaking = speakingFlag.value,
            isBuffering = bufferingFlag.value,
            timeSinceSpeakStartSeconds = dtSpeak,
            timeSincePauseSeconds = dtPause,
            speed = speedState.floatValue,
            reducedMotion = reducedMotionFlag.value
        )
    }

    private fun elapsedClockSeconds(start: Float, now: Float): Float {
        if (start < 0f) return 1f
        val diff = now - start
        return if (diff >= 0f) diff else diff + 7200f
    }
}

/**
 * Remembers a draw-phase `SpeechProsodyEnvelope` and maintains `isRingingDown = true`
 * for 600ms after playback pauses so the frame clock can render the full acoustic decay
 * before cleanly suspending.
 */
@Composable
fun rememberSpeechProsodyEnvelope(
    shaderClock: ShaderTimeSource,
    isSpeaking: Boolean,
    isBuffering: Boolean = false,
    speed: Float = 1.0f,
    reducedMotion: Boolean = false
): SpeechProsodyEnvelope {
    val envelope = remember(shaderClock) { SpeechProsodyEnvelope(shaderClock) }
    SideEffect {
        envelope.syncDiscreteState(
            isSpeaking = isSpeaking,
            isBuffering = isBuffering,
            speed = speed,
            reducedMotion = reducedMotion
        )
    }

    var previouslySpeaking by remember { mutableStateOf(isSpeaking) }
    LaunchedEffect(isSpeaking, reducedMotion) {
        if (isSpeaking) {
            previouslySpeaking = true
            envelope.isRingingDown = false
        } else if (previouslySpeaking) {
            previouslySpeaking = false
            if (!reducedMotion) {
                envelope.isRingingDown = true
                delay(620L)
                envelope.isRingingDown = false
            } else {
                envelope.isRingingDown = false
            }
        }
    }

    return envelope
}

enum class AcousticOrbMode(val shaderCode: Float) {
    PAUSED(0f),
    SPEAKING(1f),
    BUFFERING(2f),
    WAV_EXPORT(3f)
}

object PhononShaders {

    /**
     * AGSL Shader 1: Tri-Aurora Ambient Acoustic Nebula / Liquid Silk Backdrop (API 33+).
     * Reactive to all 9 creative palettes (`u_auroraA`, `u_auroraB`, `u_auroraC`, `u_accent`),
     * `u_amoledFactor` (pitch-black `#000000` abyssal troughs with concentrated jewel filaments),
     * tilt parallax, time, and prosody energy.
     */
    const val NEBULA_AGSL = """
        uniform float2 u_resolution;
        uniform float u_time;
        uniform float u_speakingEnergy;
        uniform float u_tiltX;
        uniform float u_tiltY;
        uniform float3 u_bg;
        uniform float3 u_auroraA;
        uniform float3 u_auroraB;
        uniform float3 u_auroraC;
        uniform float3 u_accent;
        uniform float u_isDark;
        uniform float u_amoledFactor;

        half4 main(float2 fragCoord) {
            float2 res = max(u_resolution, float2(1.0, 1.0));
            float2 uv = fragCoord / res;
            float aspect = res.x / res.y;
            float2 p = (uv - 0.5) * float2(aspect, 1.0);

            float2 tilt = float2(u_tiltX, u_tiltY);
            p += tilt * 0.088;

            float t = u_time * (0.22 + u_speakingEnergy * 0.34);

            float2 q = p;
            q.x += 0.28 * sin(p.y * 2.4 + t * 1.15) + 0.14 * cos(p.x * 3.1 - t * 0.75);
            q.y += 0.26 * cos(p.x * 2.1 - t * 0.95) + 0.14 * sin(p.y * 3.4 + t * 0.85);

            float silk1 = 0.5 + 0.5 * sin(q.x * 3.3 + q.y * 2.4 + t);
            float silk2 = 0.5 + 0.5 * cos(q.x * 2.6 - q.y * 3.8 - t * 1.25);
            float silk3 = 0.5 + 0.5 * sin((q.x - q.y) * 2.9 + t * 0.82);
            float rawCurtain = smoothstep(0.14, 0.94, silk1 * 0.52 + silk2 * 0.30 + silk3 * 0.18);
            float amoled = clamp(u_amoledFactor, 0.0, 1.0);
            float curtain = pow(max(rawCurtain, 0.0), mix(1.0, 2.85, amoled));

            float2 focalA = float2(-0.20 + u_tiltX * 0.14, -0.24 + u_tiltY * 0.12);
            float2 focalB = float2(0.24 - u_tiltX * 0.12, 0.26 - u_tiltY * 0.10);
            float2 focalC = float2(0.16 * sin(t * 0.65) + u_tiltX * 0.09, -0.06 + 0.14 * cos(t * 0.52));
            float glowA = exp(-dot(p - focalA, p - focalA) * mix(2.3, 5.5, amoled));
            float glowB = exp(-dot(p - focalB, p - focalB) * mix(2.1, 5.1, amoled));
            float glowC = exp(-dot(p - focalC, p - focalC) * mix(2.7, 5.8, amoled));

            float distBottom = length(p - float2(0.0, 0.36));
            float acousticWave = (0.5 + 0.5 * sin(distBottom * 18.0 - u_time * 4.4))
                * exp(-distBottom * mix(2.8, 4.2, amoled)) * u_speakingEnergy;

            float3 nebula = mix(u_auroraA, u_auroraB, curtain);
            nebula = mix(nebula, u_auroraC, clamp(silk3 * 0.55 + glowC * 0.42, 0.0, 0.82));
            nebula = mix(nebula, u_accent, clamp(acousticWave * 0.72 + glowB * 0.32 * u_speakingEnergy + amoled * curtain * 0.28, 0.0, 1.0));

            float focalField = glowA * 0.64 + glowB * 0.54 + glowC * 0.42
                + curtain * mix(0.38, 0.24 * (glowA + glowB + glowC + 0.15), amoled);
            float abyssGate = mix(1.0, smoothstep(0.11, 0.36, focalField + acousticWave * 0.85), amoled);

            float strength = (mix(0.18, 0.42, u_isDark) * focalField
                + acousticWave * mix(0.14, 0.32, u_isDark)) * abyssGate;
            float3 col = mix(u_bg, nebula, clamp(strength, 0.0, 0.80));

            float vig = 1.0 - smoothstep(0.24, 1.28, length(p * float2(0.85, 0.95)));
            col = mix(col * mix(0.96, 0.84, u_isDark * (1.0 - amoled)), col, vig);
            col = mix(col, u_bg, amoled * (1.0 - abyssGate));

            return half4(half3(clamp(col, 0.0, 1.0)), 1.0);
        }
    """

    /**
     * AGSL Shader 2: French-Joint Spine Break & Museum Metallic Foil Dispersion
     * across 3D hardcover book jackets (API 33+).
     */
    const val HOLOGRAPHIC_FOIL_AGSL = """
        uniform float2 u_resolution;
        uniform float u_time;
        uniform float u_tiltX;
        uniform float u_tiltY;
        uniform float u_intensity;
        uniform float3 u_tint;

        half4 main(float2 fragCoord) {
            float2 res = max(u_resolution, float2(1.0, 1.0));
            float2 uv = fragCoord / res;

            float spineRegion = 1.0 - smoothstep(0.076, 0.088, uv.x);
            float spineNormX = clamp(uv.x / 0.082, 0.0, 1.0);
            float spineDelta = (spineNormX - (0.42 - u_tiltX * 0.24)) * 3.4;
            float spineCylSpec = exp(-(spineDelta * spineDelta)) * spineRegion;

            float hingeDelta = (uv.x - 0.093) * 145.0;
            float hingeTrough = exp(-(hingeDelta * hingeDelta));
            float troughOcclusion = 1.0 - 0.82 * hingeTrough;

            float ridgeFacing = clamp(0.54 - u_tiltX * 0.52 + u_tiltY * 0.16, 0.14, 1.0);
            float ridgeDelta = (uv.x - 0.109) * 170.0;
            float boardRidge = exp(-(ridgeDelta * ridgeDelta)) * ridgeFacing;

            float boardMask = smoothstep(0.096, 0.118, uv.x);
            float2 rawLight = float2(0.72 + u_tiltX * 0.58, 0.66 + u_tiltY * 0.56);
            float lightLen = length(rawLight);
            float2 lightDir = (lightLen > 0.001) ? (rawLight / lightLen) : float2(0.737, 0.676);
            float proj = dot(uv - float2(0.54, 0.5), lightDir);
            float sweepCenter = (u_tiltX * 0.44 - u_tiltY * 0.34) + 0.045 * sin(u_time * 0.85);

            float bandDist = abs(proj - sweepCenter);
            float primarySpec = exp(-bandDist * bandDist * 28.0) * boardMask;
            float microGroove = 0.5 + 0.5 * sin((uv.x * 42.0 - uv.y * 26.0) + u_tiltX * 9.5);
            float foilAniso = exp(-bandDist * bandDist * 9.5) * (0.64 + 0.36 * microGroove) * boardMask;

            float dispPhase = clamp((proj - sweepCenter) * 3.4 + 0.5 + u_tiltX * 0.25, 0.0, 1.0);
            float3 champagne = float3(1.0, 0.905, 0.735);
            float3 pearlescent = float3(0.992, 0.965, 0.952);
            float3 cyanSilver = float3(0.765, 0.935, 1.0);
            float3 triDispersion = mix(
                mix(champagne, pearlescent, smoothstep(0.0, 0.5, dispPhase)),
                cyanSilver,
                smoothstep(0.48, 1.0, dispPhase)
            );
            float3 tintedFoil = mix(triDispersion, mix(u_tint, pearlescent, 0.46), 0.36);

            float edgeDist = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
            float rim = (1.0 - smoothstep(0.0, 0.048, edgeDist)) * 0.34;

            float tiltMag = clamp(length(float2(u_tiltX, u_tiltY)) * 1.35 + 0.26, 0.26, 1.0);
            float combinedSpec = (primarySpec * 0.40 + foilAniso * 0.22 + spineCylSpec * 0.34 + boardRidge * 0.52 + rim * 0.38)
                * troughOcclusion;
            float alpha = clamp(combinedSpec * u_intensity * tiltMag, 0.0, 0.64);
            float whiteCore = clamp(primarySpec * 0.62 + boardRidge * 0.72 + spineCylSpec * 0.35, 0.0, 1.0);
            float3 rgb = mix(tintedFoil, float3(1.0), whiteCore);

            return half4(half3(rgb * alpha), half(alpha));
        }
    """

    /**
     * AGSL Shader 3: Harmonic Acoustic Ribbon & 3D Liquid Wave-Fill Orb (API 33+).
     */
    const val ACOUSTIC_ORB_AGSL = """
        uniform float2 u_resolution;
        uniform float u_time;
        uniform float u_speakingEnergy;
        uniform float u_mode;
        uniform float u_progress;
        uniform float3 u_primary;
        uniform float3 u_secondary;

        half4 main(float2 fragCoord) {
            float2 res = max(u_resolution, float2(1.0, 1.0));
            float2 uv = fragCoord / res;
            float2 p = (uv - 0.5) * 2.0;
            float aspect = res.x / res.y;
            p.x *= aspect;

            float r = length(p);
            if (r > 1.0) {
                return half4(0.0);
            }

            float nz = sqrt(max(0.0, 1.0 - min(1.0, r * r)));
            float fresnel = pow(max(1.0 - nz, 0.0), 2.4);

            float3 col = mix(u_primary * 0.42, u_primary, nz * 0.85);
            float alpha = 1.0 - smoothstep(0.955, 1.0, r);

            if (u_mode > 2.5) {
                float fillY = 1.0 - clamp(u_progress, 0.0, 1.0) * 2.0;
                float waveA = 0.055 * sin(p.x * 5.2 + u_time * 3.4);
                float waveB = 0.035 * cos(p.x * 8.4 - u_time * 2.6);
                float surface = fillY + waveA + waveB;
                float inLiquid = 1.0 - smoothstep(surface - 0.035, surface + 0.035, p.y);
                float meniscus = exp(-abs(p.y - surface) * 26.0);

                float3 liquidCol = mix(u_primary, u_secondary, clamp((p.y - surface) * 0.7 + 0.35, 0.0, 1.0));
                col = mix(u_primary * 0.16, liquidCol, inLiquid);
                col += u_secondary * meniscus * 0.65;
            } else if (u_mode > 1.5) {
                float swirl = sin(p.x * 4.5 + cos(u_time * 3.0) * 2.2) * cos(p.y * 4.5 + sin(u_time * 3.0) * 2.2);
                float ring = exp(-abs(r - 0.74) * 14.0) * (0.55 + 0.45 * sin(p.x * 6.0 - p.y * 6.0 + u_time * 5.2));
                col = mix(col, u_secondary, clamp(swirl * 0.35 + 0.25, 0.0, 1.0));
                col += float3(1.0) * ring * 0.55;
            } else {
                float amp = 0.05 + 0.27 * u_speakingEnergy;
                float rib1 = exp(-abs(p.y - amp * sin(p.x * 4.2 + u_time * 4.6)) * 11.0);
                float rib2 = exp(-abs(p.y + amp * 0.82 * cos(p.x * 5.8 - u_time * 3.7)) * 13.0);
                float pulseRing = exp(-abs(r - (0.50 + 0.26 * fract(u_time * 0.65))) * 16.0) * u_speakingEnergy;
                col = mix(col, u_secondary, clamp((rib1 * 0.58 + rib2 * 0.44) * (0.30 + 0.70 * u_speakingEnergy), 0.0, 0.88));
                col += float3(1.0) * (pulseRing * 0.44 + rib1 * 0.22 * u_speakingEnergy);
            }

            float3 rawSurfN = float3(p.x, p.y, nz);
            float surfNLen = length(rawSurfN);
            float3 surfN = (surfNLen > 0.001) ? (rawSurfN / surfNLen) : float3(0.0, 0.0, 1.0);
            float3 rawSpecLight = float3(-0.38, -0.45, 0.81);
            float specLightLen = length(rawSpecLight);
            float3 specLight = (specLightLen > 0.001) ? (rawSpecLight / specLightLen) : float3(-0.384, -0.455, 0.819);
            float spec = pow(max(dot(surfN, specLight), 0.0), 18.0);
            col += float3(1.0) * spec * 0.42 + u_secondary * fresnel * 0.48;

            col = clamp(col, 0.0, 1.0);
            return half4(half3(col * alpha), half(alpha));
        }
    """

    /**
     * AGSL Shader 4: Optical Glass Dual-Edge Fresnel Rim Refraction & Inner Caustic Sheen (API 33+).
     */
    const val OPTICAL_GLASS_AGSL = """
        uniform float2 u_resolution;
        uniform float u_time;
        uniform float u_tiltX;
        uniform float u_tiltY;
        uniform float u_cornerRadius;
        uniform float u_intensity;
        uniform float3 u_accent;
        uniform float3 u_secondary;
        uniform float u_isDark;

        half4 main(float2 fragCoord) {
            float2 res = max(u_resolution, float2(2.0, 2.0));
            float2 halfSize = res * 0.5;
            float r = clamp(u_cornerRadius, 1.0, min(halfSize.x, halfSize.y));
            float2 p = fragCoord - halfSize;

            float2 innerHalf = max(halfSize - float2(r, r), float2(0.5, 0.5));
            float2 q = abs(p) - innerHalf;
            float2 qPos = max(q, float2(0.0, 0.0));
            float outsideLen = length(qPos);
            float insideDist = min(max(q.x, q.y), 0.0);
            float sdf = outsideLen + insideDist - r;

            if (sdf > 1.0) {
                return half4(0.0);
            }

            float shapeMask = 1.0 - smoothstep(-0.5, 0.75, sdf);
            float edgeDepth = max(0.0, -sdf);

            float2 rawGrad = float2(0.0, -1.0);
            if (outsideLen > 0.001) {
                rawGrad = qPos / outsideLen;
            } else if (q.x > q.y) {
                rawGrad = float2(1.0, 0.0);
            } else {
                rawGrad = float2(0.0, 1.0);
            }
            float2 signP = float2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
            float2 rawNormal = rawGrad * signP;
            float normalLen = length(rawNormal);
            float2 normal2D = (normalLen > 0.001) ? (rawNormal / normalLen) : float2(0.0, -1.0);

            float2 rawLight = float2(-0.48 + u_tiltX * 0.92, -0.62 + u_tiltY * 0.92);
            float lightLen = length(rawLight);
            float2 lightDir = (lightLen > 0.001) ? (rawLight / lightLen) : float2(-0.612, -0.791);
            float facing = max(0.0, dot(normal2D, lightDir));
            float opposite = max(0.0, dot(normal2D, -lightDir));

            float outerRim = exp(-edgeDepth * 0.62);
            float innerBevel = exp(-abs(edgeDepth - 2.2) * 0.85);
            float specCatch = outerRim * (0.20 + 0.80 * pow(max(facing, 0.0), 2.3));

            float counterRim = (outerRim * 0.65 + innerBevel * 0.55) * (opposite * opposite);
            float chromaMix = 0.5 + 0.5 * sin(normal2D.x * 3.1 - normal2D.y * 2.7 + u_time * 0.55);
            float3 counterColor = mix(u_accent, u_secondary, chromaMix);

            float2 uv = fragCoord / res;
            float2 centered = uv - 0.5;
            float causticProj = dot(centered, float2(lightDir.y, -lightDir.x));
            float causticSweep = (u_tiltX * 0.24 - u_tiltY * 0.20) + 0.035 * sin(u_time * 0.55);
            float causticDelta = (causticProj - causticSweep) * 4.2;
            float causticBand = exp(-(causticDelta * causticDelta));
            float topCrown = (1.0 - smoothstep(0.0, 0.78, uv.y)) * (0.45 + 0.55 * facing);
            float causticAlpha = (causticBand * 0.048 + topCrown * 0.036) * mix(0.60, 1.0, u_isDark);

            float3 specCol = mix(float3(1.0), u_accent, 0.12);
            float specAlpha = specCatch * mix(0.42, 0.66, u_isDark);
            float counterAlpha = counterRim * mix(0.26, 0.50, u_isDark);

            float rawSum = specAlpha + counterAlpha + causticAlpha;
            float totalAlpha = clamp(rawSum * u_intensity, 0.0, 0.78) * shapeMask;
            float denom = max(rawSum, 0.0001);
            float3 rgb = (
                specCol * specAlpha +
                counterColor * counterAlpha +
                mix(float3(1.0), counterColor, 0.32) * causticAlpha
            ) / denom;

            return half4(half3(clamp(rgb, 0.0, 1.0) * totalAlpha), half(totalAlpha));
        }
    """
}

/**
 * Isolated `@RequiresApi(33)` holder so ART class verification on API 29-32
 * never touches `android.graphics.RuntimeShader`.
 */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private object AgslShadersApi33 {

    class NebulaHandle(
        val shader: RuntimeShader,
        val paint: android.graphics.Paint
    )

    class FoilHandle(
        val shader: RuntimeShader,
        val paint: android.graphics.Paint
    )

    class OrbHandle(
        val shader: RuntimeShader,
        val paint: android.graphics.Paint
    )

    class GlassHandle(
        val shader: RuntimeShader,
        val paint: android.graphics.Paint
    )

    fun createNebula(): NebulaHandle? = runCatching {
        val rs = RuntimeShader(PhononShaders.NEBULA_AGSL)
        val p = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            shader = rs
        }
        NebulaHandle(rs, p)
    }.getOrNull()

    fun updateAndDrawNebula(
        handle: NebulaHandle,
        canvas: android.graphics.Canvas,
        width: Float,
        height: Float,
        time: Float,
        speakingEnergy: Float,
        tiltX: Float,
        tiltY: Float,
        bg: Color,
        auroraA: Color,
        auroraB: Color,
        auroraC: Color,
        accent: Color,
        isDark: Boolean,
        amoledFactor: Float
    ) {
        val rs = handle.shader
        rs.setFloatUniform("u_resolution", width, height)
        rs.setFloatUniform("u_time", time)
        rs.setFloatUniform("u_speakingEnergy", speakingEnergy)
        rs.setFloatUniform("u_tiltX", tiltX)
        rs.setFloatUniform("u_tiltY", tiltY)
        rs.setFloatUniform("u_bg", bg.red, bg.green, bg.blue)
        rs.setFloatUniform("u_auroraA", auroraA.red, auroraA.green, auroraA.blue)
        rs.setFloatUniform("u_auroraB", auroraB.red, auroraB.green, auroraB.blue)
        rs.setFloatUniform("u_auroraC", auroraC.red, auroraC.green, auroraC.blue)
        rs.setFloatUniform("u_accent", accent.red, accent.green, accent.blue)
        rs.setFloatUniform("u_isDark", if (isDark) 1f else 0f)
        rs.setFloatUniform("u_amoledFactor", amoledFactor.coerceIn(0f, 1f))
        canvas.drawRect(0f, 0f, width, height, handle.paint)
    }

    fun createFoil(): FoilHandle? = runCatching {
        val rs = RuntimeShader(PhononShaders.HOLOGRAPHIC_FOIL_AGSL)
        val p = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            shader = rs
        }
        FoilHandle(rs, p)
    }.getOrNull()

    fun updateAndDrawFoil(
        handle: FoilHandle,
        canvas: android.graphics.Canvas,
        width: Float,
        height: Float,
        time: Float,
        tiltX: Float,
        tiltY: Float,
        intensity: Float,
        tint: Color
    ) {
        val rs = handle.shader
        rs.setFloatUniform("u_resolution", width, height)
        rs.setFloatUniform("u_time", time)
        rs.setFloatUniform("u_tiltX", tiltX)
        rs.setFloatUniform("u_tiltY", tiltY)
        rs.setFloatUniform("u_intensity", intensity)
        rs.setFloatUniform("u_tint", tint.red, tint.green, tint.blue)
        canvas.drawRect(0f, 0f, width, height, handle.paint)
    }

    fun createOrb(): OrbHandle? = runCatching {
        val rs = RuntimeShader(PhononShaders.ACOUSTIC_ORB_AGSL)
        val p = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            shader = rs
        }
        OrbHandle(rs, p)
    }.getOrNull()

    fun updateAndDrawOrb(
        handle: OrbHandle,
        canvas: android.graphics.Canvas,
        width: Float,
        height: Float,
        time: Float,
        speakingEnergy: Float,
        mode: Float,
        progress: Float,
        primary: Color,
        secondary: Color
    ) {
        val rs = handle.shader
        rs.setFloatUniform("u_resolution", width, height)
        rs.setFloatUniform("u_time", time)
        rs.setFloatUniform("u_speakingEnergy", speakingEnergy)
        rs.setFloatUniform("u_mode", mode)
        rs.setFloatUniform("u_progress", progress)
        rs.setFloatUniform("u_primary", primary.red, primary.green, primary.blue)
        rs.setFloatUniform("u_secondary", secondary.red, secondary.green, secondary.blue)
        canvas.drawRect(0f, 0f, width, height, handle.paint)
    }

    fun createGlass(): GlassHandle? = runCatching {
        val rs = RuntimeShader(PhononShaders.OPTICAL_GLASS_AGSL)
        val p = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
            shader = rs
        }
        GlassHandle(rs, p)
    }.getOrNull()

    fun updateAndDrawGlass(
        handle: GlassHandle,
        canvas: android.graphics.Canvas,
        width: Float,
        height: Float,
        time: Float,
        tiltX: Float,
        tiltY: Float,
        cornerRadiusPx: Float,
        intensity: Float,
        accent: Color,
        secondary: Color,
        isDark: Boolean
    ) {
        val rs = handle.shader
        rs.setFloatUniform("u_resolution", width, height)
        rs.setFloatUniform("u_time", time)
        rs.setFloatUniform("u_tiltX", tiltX)
        rs.setFloatUniform("u_tiltY", tiltY)
        rs.setFloatUniform("u_cornerRadius", cornerRadiusPx)
        rs.setFloatUniform("u_intensity", intensity)
        rs.setFloatUniform("u_accent", accent.red, accent.green, accent.blue)
        rs.setFloatUniform("u_secondary", secondary.red, secondary.green, secondary.blue)
        rs.setFloatUniform("u_isDark", if (isDark) 1f else 0f)
        canvas.drawRect(0f, 0f, width, height, handle.paint)
    }
}

/**
 * Applies the Tri-Aurora Ambient Acoustic Nebula / Liquid Silk Backdrop shader (API 33+ AGSL,
 * API 29-32 zero-allocation Matrix-transformed RadialGradient GPU layers).
 *
 * Preserves deep `#000000` pitch-black abyssal troughs when `amoledFactor` approaches 1f.
 */
fun Modifier.acousticNebulaBackdrop(
    palette: ReaderPalette,
    timeProvider: () -> Float,
    speakingEnergyProvider: () -> Float = { 0f },
    tiltXProvider: () -> Float = { 0f },
    tiltYProvider: () -> Float = { 0f },
    amoledFactor: Float = palette.amoledFactor
): Modifier = this.drawWithCache {
    val w = size.width.coerceAtLeast(1f)
    val h = size.height.coerceAtLeast(1f)
    val auroraA = lerp(palette.highlightBg, palette.accentSecondary, if (palette.isDark) 0.36f else 0.24f)
    val auroraB = palette.auroraSecondary
    val auroraC = palette.auroraTertiary
    val accent = palette.playbackAccent
    val clampedAmoled = amoledFactor.coerceIn(0f, 1f)

    val agslHandle = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        AgslShadersApi33.createNebula()
    } else {
        null
    }

    // Pre-allocated API 29-32 multi-stop GPU shaders & matrices (zero allocations in onDrawBehind)
    val radiusA = maxOf(w, h) * (0.65f - 0.24f * clampedAmoled)
    val radiusB = maxOf(w, h) * (0.58f - 0.22f * clampedAmoled)
    val radiusC = maxOf(w, h) * (0.50f - 0.18f * clampedAmoled)
    val matrixA = Matrix()
    val matrixB = Matrix()
    val matrixC = Matrix()
    val gradA = RadialGradient(
        0f,
        0f,
        radiusA,
        intArrayOf(
            auroraA.copy(alpha = if (palette.isDark) (0.54f - 0.08f * clampedAmoled) else 0.32f).toArgb(),
            accent.copy(alpha = if (palette.isDark) (0.22f - 0.08f * clampedAmoled) else 0.12f).toArgb(),
            Color.Transparent.toArgb()
        ),
        floatArrayOf(0f, 0.52f - 0.16f * clampedAmoled, 1f),
        Shader.TileMode.CLAMP
    )
    val gradB = RadialGradient(
        0f,
        0f,
        radiusB,
        intArrayOf(
            auroraB.copy(alpha = if (palette.isDark) (0.36f + 0.04f * clampedAmoled) else 0.20f).toArgb(),
            accent.copy(alpha = if (palette.isDark) (0.22f - 0.10f * clampedAmoled) else 0.14f).toArgb(),
            Color.Transparent.toArgb()
        ),
        floatArrayOf(0f, 0.48f - 0.16f * clampedAmoled, 1f),
        Shader.TileMode.CLAMP
    )
    val gradC = RadialGradient(
        0f,
        0f,
        radiusC,
        intArrayOf(
            auroraC.copy(alpha = if (palette.isDark) (0.28f - 0.08f * clampedAmoled) else 0.16f).toArgb(),
            Color.Transparent.toArgb()
        ),
        null,
        Shader.TileMode.CLAMP
    )
    val paintA = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { shader = gradA }
    val paintB = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { shader = gradB }
    val paintC = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { shader = gradC }

    onDrawBehind {
        val t = timeProvider()
        val energy = speakingEnergyProvider().coerceIn(0f, 1f)
        val tx = tiltXProvider().coerceIn(-1f, 1f)
        val ty = tiltYProvider().coerceIn(-1f, 1f)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && agslHandle != null) {
            AgslShadersApi33.updateAndDrawNebula(
                handle = agslHandle,
                canvas = drawContext.canvas.nativeCanvas,
                width = w,
                height = h,
                time = t,
                speakingEnergy = energy,
                tiltX = tx,
                tiltY = ty,
                bg = palette.bg,
                auroraA = auroraA,
                auroraB = auroraB,
                auroraC = auroraC,
                accent = accent,
                isDark = palette.isDark,
                amoledFactor = clampedAmoled
            )
        } else {
            drawRect(palette.bg)
            val driftA = 0.12f * sin(t * 0.35f)
            val driftB = 0.12f * cos(t * 0.28f)
            val cxA = w * (0.26f + driftA - tx * 0.10f)
            val cyA = h * (0.22f + driftB - ty * 0.08f)
            val pulse = (1f + energy * 0.16f * (0.5f + 0.5f * sin(t * 3.4f))) * (1f - 0.15f * clampedAmoled)

            matrixA.reset()
            matrixA.setScale(pulse, pulse)
            matrixA.postTranslate(cxA, cyA)
            gradA.setLocalMatrix(matrixA)

            val cxB = w * (0.76f - driftB + tx * 0.10f)
            val cyB = h * (0.72f - driftA + ty * 0.08f)
            matrixB.reset()
            matrixB.setScale(pulse, pulse)
            matrixB.postTranslate(cxB, cyB)
            gradB.setLocalMatrix(matrixB)

            val cxC = w * (0.52f + 0.16f * sin(t * 0.44f) + tx * 0.07f)
            val cyC = h * (0.44f + 0.12f * cos(t * 0.36f) - ty * 0.07f)
            matrixC.reset()
            matrixC.setScale(pulse * 0.92f, pulse * 0.92f)
            matrixC.postTranslate(cxC, cyC)
            gradC.setLocalMatrix(matrixC)

            val native = drawContext.canvas.nativeCanvas
            native.drawRect(0f, 0f, w, h, paintA)
            native.drawRect(0f, 0f, w, h, paintB)
            native.drawRect(0f, 0f, w, h, paintC)
        }
    }
}

/**
 * Floating 3D Parallax Constellation & Luminous Dust-Mote Particle Layer.
 *
 * Pre-allocates deterministic `FloatArray` star/bokeh coordinates, pre-linked constellation
 * filament index pairs, and reusable `Path`/`Paint` handles inside `drawWithCache` so `onDrawBehind`
 * performs ZERO object allocations per frame!
 */
fun Modifier.floatingConstellationParticles(
    palette: ReaderPalette,
    timeProvider: () -> Float,
    speakingEnergyProvider: () -> Float = { 0f },
    tiltXProvider: () -> Float = { 0f },
    tiltYProvider: () -> Float = { 0f },
    reducedMotion: Boolean = false
): Modifier = this.drawWithCache {
    val w = size.width.coerceAtLeast(1f)
    val h = size.height.coerceAtLeast(1f)
    val particleCount = 34
    val stride = 6
    // Layout per particle: [normX, normY, depthZ (0.18..1.0), phaseRad, radiusPx, colorKind (0..3)]
    val particleData = FloatArray(particleCount * stride)
    var seed = 0x51F2A93Du.toInt()
    fun nextUnit(): Float {
        seed = seed xor (seed shl 13)
        seed = seed xor (seed ushr 17)
        seed = seed xor (seed shl 5)
        return ((seed ushr 1) and 0x7FFFFF).toFloat() / 0x7FFFFF.toFloat()
    }

    for (i in 0 until particleCount) {
        val base = i * stride
        // Stratified golden-grid distribution so motes cover the studio evenly without clumping
        val col = i % 6
        val row = i / 6
        val jitterX = 0.04f + 0.92f * ((col + 0.18f + 0.64f * nextUnit()) / 6f)
        val jitterY = 0.04f + 0.92f * ((row + 0.16f + 0.68f * nextUnit()) / 6f)
        val depthZ = when {
            i < 8 -> 0.76f + 0.24f * nextUnit()    // Foreground luminous bokeh motes & 4-point focal stars
            i < 24 -> 0.38f + 0.34f * nextUnit()   // Mid-plane constellation stars
            else -> 0.16f + 0.20f * nextUnit()     // Deep-space fine stardust
        }
        particleData[base] = jitterX.coerceIn(0.03f, 0.97f)
        particleData[base + 1] = jitterY.coerceIn(0.03f, 0.97f)
        particleData[base + 2] = depthZ
        particleData[base + 3] = nextUnit() * (2f * PI.toFloat())
        particleData[base + 4] = when {
            i < 5 -> (2.5f + 1.4f * nextUnit()).dp.toPx()   // Focal 4-point stars
            i < 8 -> (5.5f + 4.0f * nextUnit()).dp.toPx()   // Soft foreground bokeh orbs
            i < 24 -> (1.4f + 1.1f * nextUnit()).dp.toPx()  // Constellation nodes
            else -> (0.9f + 0.7f * nextUnit()).dp.toPx()    // Fine stardust
        }
        particleData[base + 5] = (i % 4).toFloat()
    }

    // Pre-link mid-plane constellation star pairs (indices 0..23) within normalized proximity
    val tempPairs = IntArray(48)
    var pairLen = 0
    val maxLinkDist = 0.25f
    for (a in 0 until 22) {
        val ax = particleData[a * stride]
        val ay = particleData[a * stride + 1]
        var linksForA = 0
        for (b in (a + 1) until 24) {
            if (pairLen >= tempPairs.size - 2 || linksForA >= 2) break
            val bx = particleData[b * stride]
            val by = particleData[b * stride + 1]
            val dist = hypot(ax - bx, ay - by)
            if (dist in 0.07f..maxLinkDist) {
                tempPairs[pairLen++] = a
                tempPairs[pairLen++] = b
                linksForA++
            }
        }
    }
    val constellationPairs = tempPairs.copyOf(pairLen)

    val liveX = FloatArray(particleCount)
    val liveY = FloatArray(particleCount)
    val liveTwinkle = FloatArray(particleCount)
    val starFlarePath = android.graphics.Path()

    val paletteColors = intArrayOf(
        palette.foilAccent.toArgb(),
        palette.accent.toArgb(),
        palette.accentSecondary.toArgb(),
        palette.auroraTertiary.toArgb()
    )
    val baseVisibility = if (palette.isDark) 1.0f else 0.62f

    val filamentPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        color = palette.foilAccent.toArgb()
        strokeWidth = 0.85.dp.toPx()
        style = android.graphics.Paint.Style.STROKE
    }
    val bokehPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.FILL
    }
    val corePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.FILL
    }
    val flarePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.STROKE
        strokeWidth = 1.05.dp.toPx()
        strokeCap = android.graphics.Paint.Cap.ROUND
    }

    val maxParallaxX = 24.dp.toPx()
    val maxParallaxY = 18.dp.toPx()
    val driftAmpX = 11.dp.toPx()
    val driftAmpY = 9.dp.toPx()

    onDrawBehind {
        val t = if (reducedMotion) 0f else timeProvider()
        val energy = speakingEnergyProvider().coerceIn(0f, 1f)
        val tx = if (reducedMotion) 0f else tiltXProvider().coerceIn(-1f, 1f)
        val ty = if (reducedMotion) 0f else tiltYProvider().coerceIn(-1f, 1f)
        val native = drawContext.canvas.nativeCanvas

        for (i in 0 until particleCount) {
            val base = i * stride
            val nx = particleData[base]
            val ny = particleData[base + 1]
            val depth = particleData[base + 2]
            val phase = particleData[base + 3]

            val driftX = if (reducedMotion) 0f else sin(t * (0.22f + depth * 0.24f) + phase) * driftAmpX * depth
            val driftY = if (reducedMotion) 0f else cos(t * (0.18f + depth * 0.20f) + phase * 1.3f) * driftAmpY * depth
            val parX = -tx * maxParallaxX * depth
            val parY = -ty * maxParallaxY * depth

            liveX[i] = (nx * w + driftX + parX).coerceIn(-20f, w + 20f)
            liveY[i] = (ny * h + driftY + parY).coerceIn(-20f, h + 20f)
            liveTwinkle[i] = if (reducedMotion) {
                0.72f
            } else {
                (0.54f + 0.46f * (0.5f + 0.5f * sin(t * (1.25f + (i % 5) * 0.32f) + phase)) + energy * 0.20f)
                    .coerceIn(0.25f, 1.0f)
            }
        }

        // 1. Gossamer constellation threads connecting mid-depth stars
        var pIdx = 0
        val maxSpanPx = minOf(w, h) * 0.34f
        while (pIdx < constellationPairs.size - 1) {
            val a = constellationPairs[pIdx]
            val b = constellationPairs[pIdx + 1]
            pIdx += 2
            val ax = liveX[a]
            val ay = liveY[a]
            val bx = liveX[b]
            val by = liveY[b]
            val d = hypot(ax - bx, ay - by)
            if (d < maxSpanPx) {
                val prox = (1f - d / maxSpanPx).coerceIn(0f, 1f)
                val shimmer = (liveTwinkle[a] + liveTwinkle[b]) * 0.5f
                val alpha = (prox * shimmer * baseVisibility * (0.20f + 0.16f * energy) * 255f)
                    .toInt()
                    .coerceIn(0, 115)
                if (alpha > 3) {
                    filamentPaint.alpha = alpha
                    native.drawLine(ax, ay, bx, by, filamentPaint)
                }
            }
        }

        // 2. Bokeh dust motes, star cores & 4-point celestial cross-flares
        for (i in 0 until particleCount) {
            val base = i * stride
            val radius = particleData[base + 4]
            val colorSlot = particleData[base + 5].toInt().coerceIn(0, 3)
            val rgb = paletteColors[colorSlot]
            val tw = liveTwinkle[i]
            val x = liveX[i]
            val y = liveY[i]

            if (i in 5..7) {
                // Soft foreground luminous bokeh orb
                bokehPaint.color = rgb
                bokehPaint.alpha = (tw * baseVisibility * 0.16f * 255f).toInt().coerceIn(0, 68)
                native.drawCircle(x, y, radius * 1.65f, bokehPaint)
                bokehPaint.alpha = (tw * baseVisibility * 0.28f * 255f).toInt().coerceIn(0, 96)
                native.drawCircle(x, y, radius * 0.78f, bokehPaint)
            } else {
                // Outer soft halo
                bokehPaint.color = rgb
                bokehPaint.alpha = (tw * baseVisibility * 0.24f * 255f).toInt().coerceIn(0, 110)
                native.drawCircle(x, y, radius * 2.3f, bokehPaint)

                // Crisp luminous star core
                corePaint.color = if (i < 5 && palette.isDark) Color.White.toArgb() else rgb
                corePaint.alpha = (tw * baseVisibility * 0.86f * 255f).toInt().coerceIn(0, 240)
                native.drawCircle(x, y, radius, corePaint)

                // 4-point celestial diamond flare on the 5 brightest focal stars
                if (i < 5) {
                    val arm = radius * (2.6f + 1.1f * tw)
                    starFlarePath.rewind()
                    starFlarePath.moveTo(x - arm, y)
                    starFlarePath.lineTo(x + arm, y)
                    starFlarePath.moveTo(x, y - arm)
                    starFlarePath.lineTo(x, y + arm)
                    flarePaint.color = rgb
                    flarePaint.alpha = (tw * baseVisibility * 0.62f * 255f).toInt().coerceIn(0, 195)
                    native.drawPath(starFlarePath, flarePaint)
                }
            }
        }
    }
}

/**
 * Draws an angle-reactive French-Joint Spine Break & Museum Metallic Foil Dispersion sheen over 3D book covers.
 * Uses hardware AGSL on API 33+ and zero-allocation Matrix-steered champagne/pearlescent/cyan-silver
 * LinearGradient + independent spine-cylinder & board-ridge highlights on API 29-32.
 */
fun Modifier.holographicFoilSheen(
    tint: Color,
    timeProvider: () -> Float,
    tiltXProvider: () -> Float,
    tiltYProvider: () -> Float,
    intensityProvider: () -> Float = { 0.85f }
): Modifier = this.drawWithCache {
    val w = size.width.coerceAtLeast(1f)
    val h = size.height.coerceAtLeast(1f)

    val agslHandle = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        AgslShadersApi33.createFoil()
    } else {
        null
    }

    val span = maxOf(w, h) * 1.4f
    val boardStartX = w * 0.106f
    val spineEndX = w * 0.084f
    val foilMatrix = Matrix()
    val spineMatrix = Matrix()
    val champagne = Color(0xFFFFE7BC)
    val pearlescent = Color(0xFFFDF6F3)
    val cyanSilver = Color(0xFFC3EEFF)

    val foilGrad = LinearGradient(
        -span * 0.5f,
        -span * 0.5f,
        span * 0.5f,
        span * 0.5f,
        intArrayOf(
            Color.Transparent.toArgb(),
            champagne.copy(alpha = 0.34f).toArgb(),
            pearlescent.copy(alpha = 0.52f).toArgb(),
            tint.copy(alpha = 0.30f).toArgb(),
            cyanSilver.copy(alpha = 0.32f).toArgb(),
            Color.Transparent.toArgb()
        ),
        floatArrayOf(0.16f, 0.34f, 0.48f, 0.58f, 0.72f, 0.88f),
        Shader.TileMode.CLAMP
    )
    val spineCylGrad = LinearGradient(
        0f,
        0f,
        spineEndX.coerceAtLeast(1f),
        0f,
        intArrayOf(
            Color.Transparent.toArgb(),
            pearlescent.copy(alpha = 0.38f).toArgb(),
            champagne.copy(alpha = 0.22f).toArgb(),
            Color.Transparent.toArgb()
        ),
        floatArrayOf(0f, 0.38f, 0.68f, 1f),
        Shader.TileMode.CLAMP
    )
    val foilPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        shader = foilGrad
    }
    val spineCylPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        shader = spineCylGrad
    }
    val ridgePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        color = pearlescent.toArgb()
        strokeWidth = 1.1.dp.toPx()
    }

    onDrawWithContent {
        drawContent()
        val t = timeProvider()
        val tx = tiltXProvider().coerceIn(-1f, 1f)
        val ty = tiltYProvider().coerceIn(-1f, 1f)
        val intensity = intensityProvider().coerceIn(0f, 1.5f)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && agslHandle != null) {
            AgslShadersApi33.updateAndDrawFoil(
                handle = agslHandle,
                canvas = drawContext.canvas.nativeCanvas,
                width = w,
                height = h,
                time = t,
                tiltX = tx,
                tiltY = ty,
                intensity = intensity,
                tint = tint
            )
        } else {
            val native = drawContext.canvas.nativeCanvas
            val shiftX = w * 0.54f + tx * w * 0.50f + sin(t * 0.85f) * w * 0.05f
            val shiftY = h * 0.5f - ty * h * 0.42f
            foilMatrix.reset()
            foilMatrix.setRotate(tx * 22f - ty * 14f)
            foilMatrix.postTranslate(shiftX, shiftY)
            foilGrad.setLocalMatrix(foilMatrix)

            val tiltMag = abs(tx).coerceAtLeast(abs(ty))
            foilPaint.alpha = ((0.38f + 0.62f * tiltMag) * intensity * 255f)
                .toInt()
                .coerceIn(0, 220)
            native.drawRect(boardStartX, 0f, w, h, foilPaint)

            spineMatrix.reset()
            spineMatrix.setTranslate(-tx * spineEndX * 0.25f, 0f)
            spineCylGrad.setLocalMatrix(spineMatrix)
            spineCylPaint.alpha = ((0.35f + 0.45f * tiltMag) * intensity * 255f).toInt().coerceIn(0, 190)
            native.drawRect(0f, 0f, spineEndX, h, spineCylPaint)

            val ridgeX = w * 0.109f
            val ridgeAlpha = ((0.30f + 0.50f * (0.5f - tx * 0.5f)) * intensity * 255f).toInt().coerceIn(0, 200)
            ridgePaint.alpha = ridgeAlpha
            native.drawLine(ridgeX, 1.dp.toPx(), ridgeX, h - 1.dp.toPx(), ridgePaint)
        }
    }
}

/**
 * Draws the 3D Harmonic Acoustic Ribbon / Liquid Wave-Fill Orb shader.
 * Powers both the floating spatial transport Play/Pause core and the Chapter WAV Export 3D orb.
 */
fun Modifier.harmonicAcousticOrb(
    primaryColor: Color,
    secondaryColor: Color,
    timeProvider: () -> Float,
    speakingEnergyProvider: () -> Float,
    modeProvider: () -> AcousticOrbMode,
    progressProvider: () -> Float = { 0f }
): Modifier = this.drawWithCache {
    val w = size.width.coerceAtLeast(1f)
    val h = size.height.coerceAtLeast(1f)
    val cx = w * 0.5f
    val cy = h * 0.5f
    val radius = minOf(w, h) * 0.5f

    val agslHandle = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        AgslShadersApi33.createOrb()
    } else {
        null
    }

    // Pre-allocated API 29-32 fallback paths, gradients & paints (zero per-frame allocations!)
    val clipCircle = android.graphics.Path().apply {
        addCircle(cx, cy, radius, android.graphics.Path.Direction.CW)
    }
    val wavePath = android.graphics.Path()
    val liquidGrad = LinearGradient(
        0f,
        0f,
        0f,
        h,
        intArrayOf(secondaryColor.toArgb(), primaryColor.toArgb()),
        null,
        Shader.TileMode.CLAMP
    )
    val baseGrad = RadialGradient(
        cx - radius * 0.3f,
        cy - radius * 0.32f,
        radius * 1.35f,
        intArrayOf(
            secondaryColor.copy(alpha = 0.92f).toArgb(),
            primaryColor.toArgb(),
            primaryColor.copy(alpha = 0.72f).toArgb()
        ),
        floatArrayOf(0f, 0.62f, 1f),
        Shader.TileMode.CLAMP
    )
    val basePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        shader = baseGrad
    }
    val dimBasePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        color = primaryColor.copy(alpha = 0.22f).toArgb()
    }
    val liquidPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        shader = liquidGrad
    }
    val ringPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.STROKE
        strokeWidth = (radius * 0.055f).coerceAtLeast(1.5f)
        color = Color.White.copy(alpha = 0.45f).toArgb()
    }

    onDrawBehind {
        val t = timeProvider()
        val energy = speakingEnergyProvider().coerceIn(0f, 1f)
        val mode = modeProvider()
        val progress = progressProvider().coerceIn(0f, 1f)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && agslHandle != null) {
            AgslShadersApi33.updateAndDrawOrb(
                handle = agslHandle,
                canvas = drawContext.canvas.nativeCanvas,
                width = w,
                height = h,
                time = t,
                speakingEnergy = energy,
                mode = mode.shaderCode,
                progress = progress,
                primary = primaryColor,
                secondary = secondaryColor
            )
        } else {
            val native = drawContext.canvas.nativeCanvas
            val saveCount = native.save()
            native.clipPath(clipCircle)

            if (mode == AcousticOrbMode.WAV_EXPORT) {
                native.drawCircle(cx, cy, radius, dimBasePaint)
                val fillY = h * (1f - progress)
                wavePath.rewind()
                wavePath.moveTo(0f, h)
                wavePath.lineTo(0f, fillY)
                val steps = 20
                val stepW = w / steps
                for (i in 0..steps) {
                    val x = i * stepW
                    val y = fillY + radius * 0.08f * sin((i.toFloat() / steps) * 2f * PI.toFloat() * 1.5f + t * 3.4f)
                    wavePath.lineTo(x, y)
                }
                wavePath.lineTo(w, h)
                wavePath.close()
                native.drawPath(wavePath, liquidPaint)
            } else {
                native.drawCircle(cx, cy, radius, basePaint)
                val ringPhase = (t * 0.65f) % 1f
                val ringR = radius * (0.38f + 0.56f * ringPhase)
                ringPaint.alpha = (((1f - ringPhase) * (0.25f + 0.65f * energy)) * 255f).toInt().coerceIn(0, 220)
                native.drawCircle(cx, cy, ringR, ringPaint)
            }

            native.restoreToCount(saveCount)
        }
    }
}

/**
 * Optical Glass Dual-Edge Fresnel Rim Refraction & Inner Caustic Sheen (`Modifier.opticalGlassBevel`).
 */
fun Modifier.opticalGlassBevel(
    palette: ReaderPalette,
    cornerRadius: Dp = 24.dp,
    timeProvider: () -> Float = { 0f },
    tiltXProvider: () -> Float = { 0f },
    tiltYProvider: () -> Float = { 0f },
    accentOverride: Color? = null,
    intensity: Float = 1.0f
): Modifier = this.drawWithCache {
    val w = size.width.coerceAtLeast(2f)
    val h = size.height.coerceAtLeast(2f)
    val rPx = cornerRadius.toPx().coerceIn(1f, minOf(w, h) * 0.5f)
    val accent = accentOverride ?: palette.playbackAccent
    val secondary = palette.auroraSecondary

    val agslHandle = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        AgslShadersApi33.createGlass()
    } else {
        null
    }

    // Pre-allocated API 29-32 dual-edge Fresnel rim + internal caustic sheen
    val diag = maxOf(w, h) * 1.25f
    val rimMatrix = Matrix()
    val causticMatrix = Matrix()
    val rimGrad = LinearGradient(
        -diag * 0.5f,
        -diag * 0.5f,
        diag * 0.5f,
        diag * 0.5f,
        intArrayOf(
            Color.White.copy(alpha = if (palette.isDark) 0.62f else 0.78f).toArgb(),
            accent.copy(alpha = if (palette.isDark) 0.24f else 0.16f).toArgb(),
            Color.Transparent.toArgb(),
            secondary.copy(alpha = if (palette.isDark) 0.34f else 0.22f).toArgb(),
            accent.copy(alpha = if (palette.isDark) 0.52f else 0.36f).toArgb()
        ),
        floatArrayOf(0f, 0.24f, 0.50f, 0.78f, 1f),
        Shader.TileMode.CLAMP
    )
    val causticGrad = LinearGradient(
        -w * 0.45f,
        -h * 0.55f,
        w * 0.45f,
        h * 0.55f,
        intArrayOf(
            Color.White.copy(alpha = if (palette.isDark) 0.065f else 0.12f).toArgb(),
            Color.Transparent.toArgb(),
            secondary.copy(alpha = if (palette.isDark) 0.045f else 0.03f).toArgb()
        ),
        floatArrayOf(0f, 0.52f, 1f),
        Shader.TileMode.CLAMP
    )
    val rimStroke = 1.4.dp.toPx()
    val outerRect = RectF(
        rimStroke * 0.5f,
        rimStroke * 0.5f,
        w - rimStroke * 0.5f,
        h - rimStroke * 0.5f
    )
    val causticRect = RectF(1f, 1f, w - 1f, h - 1f)
    val rimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.STROKE
        strokeWidth = rimStroke
        shader = rimGrad
    }
    val causticPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
        style = android.graphics.Paint.Style.FILL
        shader = causticGrad
    }

    onDrawWithContent {
        drawContent()
        val t = timeProvider()
        val tx = tiltXProvider().coerceIn(-1f, 1f)
        val ty = tiltYProvider().coerceIn(-1f, 1f)
        val clampedIntensity = intensity.coerceIn(0f, 1.5f)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && agslHandle != null) {
            AgslShadersApi33.updateAndDrawGlass(
                handle = agslHandle,
                canvas = drawContext.canvas.nativeCanvas,
                width = w,
                height = h,
                time = t,
                tiltX = tx,
                tiltY = ty,
                cornerRadiusPx = rPx,
                intensity = clampedIntensity,
                accent = accent,
                secondary = secondary,
                isDark = palette.isDark
            )
        } else {
            val native = drawContext.canvas.nativeCanvas
            val angleDeg = tx * 38f - ty * 28f
            causticMatrix.reset()
            causticMatrix.setRotate(angleDeg * 0.5f)
            causticMatrix.postTranslate(w * 0.5f + tx * w * 0.16f, h * 0.45f + ty * h * 0.14f)
            causticGrad.setLocalMatrix(causticMatrix)
            causticPaint.alpha = (255f * clampedIntensity.coerceAtMost(1f)).toInt().coerceIn(0, 255)
            native.drawRoundRect(causticRect, rPx, rPx, causticPaint)

            rimMatrix.reset()
            rimMatrix.setRotate(angleDeg)
            rimMatrix.postTranslate(w * 0.5f + tx * w * 0.12f, h * 0.5f + ty * h * 0.12f)
            rimGrad.setLocalMatrix(rimMatrix)
            rimPaint.alpha = (235f * clampedIntensity.coerceAtMost(1f)).toInt().coerceIn(0, 255)
            native.drawRoundRect(outerRect, rPx, rPx, rimPaint)
        }
    }
}
