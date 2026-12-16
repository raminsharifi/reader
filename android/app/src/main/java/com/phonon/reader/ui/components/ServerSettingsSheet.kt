package com.phonon.reader.ui.components

import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import androidx.annotation.StringRes
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.CloudDone
import androidx.compose.material.icons.rounded.CloudDownload
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.VpnKey
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.phonon.reader.R
import com.phonon.reader.model.CatalogModel
import com.phonon.reader.model.NarrationProfile
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.ui.ServerUiState
import com.phonon.reader.ui.motion.spatialStaggeredEntrance
import com.phonon.reader.ui.shaders.AcousticOrbMode
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.shaders.ShaderClockMode
import com.phonon.reader.ui.shaders.ShaderTimeSource
import com.phonon.reader.ui.shaders.harmonicAcousticOrb
import com.phonon.reader.ui.shaders.opticalGlassBevel
import com.phonon.reader.ui.shaders.rememberPhononShaderClock
import com.phonon.reader.ui.theme.LocalReaderPalette
import kotlinx.coroutines.delay
import kotlin.math.cos
import kotlin.math.sin

@get:StringRes
internal val NarrationProfile.displayName: Int
    get() = when (this) {
        NarrationProfile.STUDIO -> R.string.profile_studio
        NarrationProfile.BATTERY -> R.string.profile_battery
        NarrationProfile.HOMELAB -> R.string.profile_server
    }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ServerSettingsSheet(
    preferences: ReaderPreferences,
    serverState: ServerUiState,
    onDismiss: () -> Unit,
    onRefreshVpn: () -> Unit,
    onTestAndListModels: (String) -> Unit,
    onSelectModel: (url: String, modelId: String) -> Unit,
    onSelectProfile: (NarrationProfile, String) -> Unit,
    onFallback: (Boolean) -> Unit,
    onSelectVoice: (String) -> Unit
) {
    val palette = LocalReaderPalette.current
    val motionScale = LocalSystemMotionScale.current
    val reducedMotion = motionScale == 0f
    var isSheetEntranceAwake by remember { mutableStateOf(!reducedMotion) }
    LaunchedEffect(reducedMotion) {
        if (!reducedMotion) {
            isSheetEntranceAwake = true
            delay(1500L)
            isSheetEntranceAwake = false
        } else {
            isSheetEntranceAwake = false
        }
    }
    val sheetFullRate = !reducedMotion && (
        isSheetEntranceAwake ||
            serverState.isTesting ||
            serverState.isConfiguringModel ||
            serverState.installProgress != null
        )
    val clock = rememberPhononShaderClock(
        mode = when {
            reducedMotion -> ShaderClockMode.SUSPENDED
            sheetFullRate -> ShaderClockMode.FULL_RATE
            else -> ShaderClockMode.AMBIENT_30FPS
        }
    )

    var urlInput by remember(preferences.speechBackendUrl) {
        mutableStateOf(preferences.speechBackendUrl)
    }
    var customModelInput by remember(preferences.speechModel.repo) {
        mutableStateOf(preferences.speechModel.repo)
    }
    var catalogSearch by remember { mutableStateOf("") }

    LaunchedEffect(Unit) {
        onRefreshVpn()
    }

    val filteredCatalog = remember(serverState.catalog, catalogSearch, preferences.speechModel.repo) {
        val activeRepo = preferences.speechModel.repo
        val ordered = serverState.catalog.sortedWith(
            compareByDescending<CatalogModel> { it.installed }
                .thenByDescending { it.installed && it.id == activeRepo }
                .thenByDescending { it.runScore }
                .thenBy { it.name.lowercase() }
        )
        val q = catalogSearch.trim().lowercase()
        if (q.isEmpty()) {
            ordered
        } else {
            ordered.filter {
                it.name.lowercase().contains(q) ||
                    it.id.lowercase().contains(q) ||
                    it.releaseDate.lowercase().contains(q) ||
                    it.runFitLabel.lowercase().contains(q)
            }
        }
    }

    SpatialGlassSheetShell(onDismiss = onDismiss) {
        LazyColumn(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .imePadding(),
            contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 4.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(13.dp)
        ) {
            item(key = "narration") {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(R.string.narration), color = palette.text, fontSize = 21.sp, fontWeight = FontWeight.Bold)
                    Text(stringResource(R.string.offline_voices_hint),
                        color = palette.textMuted, fontSize = 13.sp)
                    val busy = serverState.downloadingVoice != null || serverState.isConfiguringModel
                    @Composable
                    fun choice(profile: NarrationProfile, voice: String, subtitle: String) {
                        val server = profile == NarrationProfile.HOMELAB
                        val installed = server || voice in serverState.installedVoices
                        val active = installed && preferences.narrationProfile == profile &&
                            (server || preferences.localVoice == voice)
                        val action = when {
                            serverState.downloadingVoice == voice -> stringResource(R.string.percent, serverState.downloadPercent)
                            active -> stringResource(R.string.narration_selected)
                            installed -> stringResource(R.string.action_use)
                            else -> stringResource(R.string.download_use)
                        }
                        androidx.compose.material3.Surface(
                            onClick = { onSelectProfile(profile, voice) },
                            enabled = !busy && !active,
                            shape = RoundedCornerShape(16.dp),
                            color = if (active) palette.highlightBg else palette.surfaceAlt,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                        ) {
                            AdaptiveSettingsActions(
                                minInlineWidth = 290.dp,
                                modifier = Modifier.padding(14.dp)
                            ) {
                                Column(Modifier.weight(1f)) {
                                    Text(stringResource(profile.displayName), fontWeight = FontWeight.SemiBold, color = palette.text)
                                    Text(subtitle, fontSize = 12.sp, color = palette.textMuted)
                                }
                                Text(action, color = palette.playbackAccent, fontSize = 12.sp)
                            }
                        }
                    }
                    choice(NarrationProfile.STUDIO, "alba", stringResource(R.string.voice_package, stringResource(R.string.voice_alba), 134))
                    choice(NarrationProfile.STUDIO, "anna", stringResource(R.string.voice_package, stringResource(R.string.voice_anna), 136))
                    choice(NarrationProfile.BATTERY, "default", stringResource(R.string.voice_package, stringResource(R.string.voice_phonon), 85))
                    choice(NarrationProfile.HOMELAB, "server", stringResource(R.string.stream_over_tailscale))
                    serverState.localError?.let { Text(it, color = palette.badgeWarnFg) }
                    if (preferences.local) {
                        val target = preferences.speechBackendUrl
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            androidx.compose.material3.Checkbox(
                                checked = preferences.allowFallback,
                                enabled = target.isNotBlank(),
                                onCheckedChange = onFallback
                            )
                            Text(if (target.isBlank()) stringResource(R.string.fallback_configuration_hint)
                                else stringResource(R.string.fallback_consent, target),
                                color = palette.text, fontSize = 13.sp)
                        }
                    }
                }
            }

            // Header + Live 3D Tailscale VPN Beacon
            item(key = "header", contentType = "server_header") {
                AdaptiveSettingsActions(minInlineWidth = 315.dp) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.weight(1f)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Dns,
                            contentDescription = null,
                            tint = palette.accent,
                            modifier = Modifier.size(24.dp)
                        )
                        Column {
                            Text(
                                text = stringResource(R.string.homelab_speech_server),
                                fontFamily = FontFamily.Serif,
                                fontSize = 20.sp,
                                fontWeight = FontWeight.Bold,
                                color = palette.text
                            )
                            Text(
                                text = stringResource(R.string.homelab_description),
                                fontSize = 12.sp,
                                color = palette.textMuted
                            )
                        }
                    }

                    val beaconPrimary = if (serverState.vpnActive) Color(0xFF10B981) else Color(0xFFF59E0B)
                    val beaconSecondary = if (serverState.vpnActive) Color(0xFF38BDF8) else Color(0xFFFDE68A)
                    Row(
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .settingsPress(onClick = onRefreshVpn)
                            .clip(CircleShape)
                            .background(if (serverState.vpnActive) palette.badgeOkBg else palette.badgeWarnBg)
                            .border(1.dp, beaconPrimary.copy(alpha = 0.45f), CircleShape)
                            .padding(start = 7.dp, end = 11.dp, top = 5.dp, bottom = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .size(14.dp)
                                .harmonicAcousticOrb(
                                    primaryColor = beaconPrimary,
                                    secondaryColor = beaconSecondary,
                                    timeProvider = clock::timeSeconds,
                                    speakingEnergyProvider = { if (serverState.vpnActive) 0.7f else 0.2f },
                                    modeProvider = {
                                        if (serverState.vpnActive) AcousticOrbMode.SPEAKING else AcousticOrbMode.PAUSED
                                    }
                                )
                        )
                        Icon(
                            imageVector = Icons.Rounded.VpnKey,
                            contentDescription = null,
                            tint = if (serverState.vpnActive) palette.badgeOkFg else palette.badgeWarnFg,
                            modifier = Modifier.size(12.dp)
                        )
                        Text(
                            text = if (serverState.vpnActive) stringResource(R.string.tailscale_on) else stringResource(R.string.vpn_off),
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = if (serverState.vpnActive) palette.badgeOkFg else palette.badgeWarnFg
                        )
                    }
                }
            }

            // Animated Homelab Neural GPU Topology Canvas (Phone 3D Node <-> Tailscale Bezier <-> Multi-Core CUDA GPU Prism)
            item(key = "gpu-topology-canvas", contentType = "gpu_topology") {
                HomelabNeuralGpuTopologyCanvas(
                    vpnActive = serverState.vpnActive,
                    serverConfigured = preferences.speechBackendUrl.isNotBlank(),
                    isBusy = serverState.isTesting || serverState.isConfiguringModel,
                    activeDeviceLabel = preferences.speechModel.device.uppercase().ifBlank { stringResource(R.string.cuda_gguf) },
                    activeModelLabel = preferences.speechModel.repo.substringAfterLast('/').ifBlank { stringResource(R.string.audio_cpp) },
                    shaderClock = clock,
                    reducedMotion = reducedMotion
                )
            }

            // URL Input Well
            item(key = "url-input", contentType = "url_input") {
                OutlinedTextField(
                    value = urlInput,
                    onValueChange = { urlInput = it },
                    modifier = Modifier.fillMaxWidth(),
                    label = { Text(stringResource(R.string.tailscale_homelab_url)) },
                    placeholder = { Text(stringResource(R.string.homelab_url_hint)) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Uri,
                        imeAction = ImeAction.Go
                    ),
                    keyboardActions = KeyboardActions(
                        onGo = { onTestAndListModels(urlInput) }
                    ),
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedBorderColor = palette.accent,
                        unfocusedBorderColor = palette.border,
                        focusedContainerColor = palette.bg.copy(alpha = 0.48f),
                        unfocusedContainerColor = palette.bg.copy(alpha = 0.36f),
                        focusedTextColor = palette.text,
                        unfocusedTextColor = palette.text,
                        focusedLabelColor = palette.accent,
                        unfocusedLabelColor = palette.textMuted
                    ),
                    shape = RoundedCornerShape(16.dp)
                )
            }

            // Sculpted 3D Tactile Action Capsules (List Models & Activate Model)
            item(key = "actions", contentType = "server_actions") {
                val actionsEnabled = !serverState.isTesting && !serverState.isConfiguringModel && urlInput.isNotBlank()
                val actionShape = RoundedCornerShape(16.dp)

                AdaptiveSettingsActions(minInlineWidth = 270.dp) {
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .settingsPress(
                                enabled = actionsEnabled,
                                directionalTiltYDeg = -8f,
                                pressedScale = 0.94f,
                                onClick = { if (actionsEnabled) onTestAndListModels(urlInput) }
                            )
                            .clip(actionShape)
                            .background(if (actionsEnabled) palette.accent else palette.surfaceAlt.copy(alpha = 0.55f))
                            .border(
                                width = 1.dp,
                                color = if (actionsEnabled) Color.White.copy(alpha = 0.32f) else palette.border,
                                shape = actionShape
                            )
                            .opticalGlassBevel(palette = palette, cornerRadius = 16.dp)
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.Center
                    ) {
                        val fg = if (actionsEnabled) palette.accentFg else palette.textMuted
                        if (serverState.isTesting) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = fg
                            )
                            Spacer(Modifier.width(8.dp))
                            Text(stringResource(R.string.connecting), color = fg, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                        } else {
                            Icon(Icons.Rounded.Refresh, contentDescription = null, tint = fg, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text(stringResource(R.string.list_models), color = fg, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                        }
                    }

                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .settingsPress(
                                enabled = actionsEnabled,
                                directionalTiltYDeg = 8f,
                                pressedScale = 0.94f,
                                onClick = { if (actionsEnabled) onSelectModel(urlInput, customModelInput) }
                            )
                            .clip(actionShape)
                            .background(palette.surfaceAlt)
                            .border(1.dp, palette.glassBorder, actionShape)
                            .opticalGlassBevel(palette = palette, cornerRadius = 16.dp)
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.Center
                    ) {
                        Text(
                            text = if (customModelInput.isBlank()) stringResource(R.string.use_default) else stringResource(R.string.activate_model),
                            color = if (actionsEnabled) palette.text else palette.textMuted,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            textAlign = TextAlign.Center
                        )
                    }
                }
            }

            // Animated Holographic Download / GPU Load Progress Ribbon
            if (serverState.isConfiguringModel) {
                item(key = "progress", contentType = "install_progress") {
                    val prog = serverState.installProgress
                    val determinateFraction = if (prog != null && prog.percent in 0..100) {
                        (prog.percent / 100f).coerceIn(0f, 1f)
                    } else {
                        -1f
                    }
                    HolographicInstallRibbonCard(
                        phase = prog?.phase,
                        percent = prog?.percent ?: -1,
                        determinateFraction = determinateFraction,
                        shaderClock = clock
                    )
                }
            }

            // Error Feedback
            serverState.errorMessage?.let { err ->
                item(key = "error", contentType = "error_box") {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(palette.badgeWarnBg)
                            .border(1.dp, palette.badgeWarnFg.copy(alpha = 0.35f), RoundedCornerShape(14.dp))
                            .padding(14.dp)
                    ) {
                        Text(err, fontSize = 13.sp, color = palette.badgeWarnFg, lineHeight = 18.sp)
                    }
                }
            }

            // Status Feedback
            serverState.statusMessage?.let { msg ->
                if (serverState.errorMessage == null) {
                    item(key = "status", contentType = "status_box") {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(14.dp))
                                .background(palette.badgeOkBg)
                                .border(1.dp, palette.badgeOkFg.copy(alpha = 0.35f), RoundedCornerShape(14.dp))
                                .padding(14.dp)
                        ) {
                            Text(msg, fontSize = 13.sp, color = palette.badgeOkFg, fontWeight = FontWeight.Medium)
                        }
                    }
                }
            }

            // Active Model Summary + 3D Tactile Acoustic Voice Capsules
            if (preferences.speechModel.repo.isNotBlank()) {
                item(key = "active-model", contentType = "active_model_card") {
                    val cardShape = RoundedCornerShape(18.dp)
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(cardShape)
                            .background(palette.surfaceAlt)
                            .border(1.dp, palette.glassBorder, cardShape)
                            .opticalGlassBevel(palette = palette, cornerRadius = 18.dp)
                            .padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        AdaptiveSettingsActions(minInlineWidth = 245.dp) {
                            Row(
                                modifier = Modifier.weight(1f),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Icon(
                                    Icons.Rounded.GraphicEq,
                                    contentDescription = null,
                                    tint = palette.playbackAccent,
                                    modifier = Modifier.size(18.dp)
                                )
                                Text(
                                    text = stringResource(R.string.server_model, preferences.speechModel.repo),
                                    fontSize = 13.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = palette.text
                                )
                            }
                            if (preferences.speechModel.device.isNotBlank()) {
                                Text(
                                    text = preferences.speechModel.device.uppercase(),
                                    fontSize = 10.5.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = palette.accent,
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .background(palette.highlightBg)
                                        .padding(horizontal = 8.dp, vertical = 3.dp)
                                )
                            }
                        }

                        if (preferences.speechModel.voices.size > 1) {
                            Text(
                                text = pluralStringResource(R.plurals.select_voice, preferences.speechModel.voices.size, preferences.speechModel.voices.size),
                                fontSize = 12.sp,
                                color = palette.textMuted
                            )
                            FlowRow(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                preferences.speechModel.voices.forEach { voice ->
                                    AcousticVoiceCapsule(
                                        voice = voice,
                                        selected = preferences.voice == voice,
                                        shaderClock = clock,
                                        reducedMotion = reducedMotion,
                                        onClick = { onSelectVoice(voice) }
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // Server Model Catalog OR 3-Step Spatial Homelab Blueprint Card
            if (serverState.catalog.isNotEmpty()) {
                item(key = "catalog-divider", contentType = "divider") {
                    HorizontalDivider(color = palette.border)
                }
                item(key = "catalog-search", contentType = "catalog_search") {
                    OutlinedTextField(
                        value = catalogSearch,
                        onValueChange = { catalogSearch = it },
                        modifier = Modifier.fillMaxWidth(),
                        placeholder = { Text(pluralStringResource(R.plurals.filter_models, serverState.catalog.size, serverState.catalog.size)) },
                        leadingIcon = { Icon(Icons.Rounded.Search, contentDescription = null, tint = palette.accent) },
                        singleLine = true,
                        shape = RoundedCornerShape(14.dp),
                        colors = OutlinedTextFieldDefaults.colors(
                            focusedBorderColor = palette.accent,
                            unfocusedBorderColor = palette.border,
                            focusedContainerColor = palette.bg.copy(alpha = 0.45f),
                            unfocusedContainerColor = palette.bg.copy(alpha = 0.35f),
                            focusedTextColor = palette.text,
                            unfocusedTextColor = palette.text
                        )
                    )
                }

                itemsIndexed(
                    items = filteredCatalog,
                    key = { _, item -> item.id },
                    contentType = { _, _ -> "catalog_model_row" }
                ) { index, item ->
                    CatalogModelRow(
                        item = item,
                        index = index,
                        isActive = preferences.speechModel.repo == item.id,
                        enabled = !serverState.isConfiguringModel,
                        reducedMotion = reducedMotion,
                        onClick = {
                            customModelInput = item.id
                            onSelectModel(urlInput, item.id)
                        }
                    )
                }
            } else {
                item(key = "setup-blueprint", contentType = "setup_blueprint") {
                    SpatialHomelabBlueprintCard(reducedMotion = reducedMotion)
                }
            }
        }
    }
}

/**
 * Animated Homelab Neural GPU Topology Canvas:
 * - Left: 3D tilted Android Studio handset node with live miniature acoustic EQ bars
 * - Center: Dual encrypted Tailscale WireGuard cubic-Bezier arcs with analytically streamed
 *   luminous packet pearls (`B(u)`) + central WireGuard shield prism
 * - Right: 3D isometric multi-core CUDA / GGUF GPU accelerator prism with pulsing 3x3 tensor core die
 *
 * Pre-allocates all `Path`, `RectF`, `LinearGradient`, `RadialGradient`, and `Paint` objects
 * inside `drawWithCache` so `onDrawBehind` performs ZERO object allocations per frame!
 */
@Composable
private fun HomelabNeuralGpuTopologyCanvas(
    vpnActive: Boolean,
    serverConfigured: Boolean,
    isBusy: Boolean,
    activeDeviceLabel: String,
    activeModelLabel: String,
    shaderClock: ShaderTimeSource,
    reducedMotion: Boolean
) {
    val palette = LocalReaderPalette.current
    val linked = vpnActive && serverConfigured
    val cardShape = RoundedCornerShape(20.dp)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(cardShape)
            .background(palette.surfaceAlt.copy(alpha = if (palette.isDark) 0.82f else 0.90f))
            .border(1.dp, palette.glassBorder, cardShape)
            .opticalGlassBevel(
                palette = palette,
                cornerRadius = 20.dp,
                timeProvider = shaderClock::timeSeconds
            )
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(114.dp)
                .drawWithCache {
                    val w = size.width.coerceAtLeast(16f)
                    val h = size.height.coerceAtLeast(16f)

                    val phoneCx = w * 0.14f
                    val phoneCy = h * 0.54f
                    val gpuCx = w * 0.85f
                    val gpuCy = h * 0.54f
                    val midCx = w * 0.50f
                    val midCy = h * 0.50f

                    // Perspective studio floor grid
                    val gridPath = Path().apply {
                        val floorTop = h * 0.68f
                        val floorBot = h * 0.96f
                        for (row in 0..3) {
                            val y = floorTop + (floorBot - floorTop) * (row / 3f)
                            moveTo(w * 0.04f, y)
                            lineTo(w * 0.96f, y)
                        }
                        for (col in -3..3) {
                            val topX = midCx + col * (w * 0.10f)
                            val botX = midCx + col * (w * 0.155f)
                            moveTo(topX, floorTop)
                            lineTo(botX, floorBot)
                        }
                    }

                    // Left 3D isometric phone slab
                    val pw = 20.dp.toPx()
                    val ph = 32.dp.toPx()
                    val skewX = 4.dp.toPx()
                    val depthTh = 3.5.dp.toPx()
                    val phoneSidePath = Path().apply {
                        moveTo(phoneCx - pw + skewX, phoneCy + ph)
                        lineTo(phoneCx + pw - skewX, phoneCy + ph)
                        lineTo(phoneCx + pw - skewX + depthTh, phoneCy + ph + depthTh)
                        lineTo(phoneCx - pw + skewX + depthTh, phoneCy + ph + depthTh)
                        close()
                    }
                    val phoneFacePath = Path().apply {
                        moveTo(phoneCx - pw + skewX, phoneCy - ph)
                        lineTo(phoneCx + pw + skewX, phoneCy - ph + 2.dp.toPx())
                        lineTo(phoneCx + pw - skewX, phoneCy + ph)
                        lineTo(phoneCx - pw - skewX, phoneCy + ph - 2.dp.toPx())
                        close()
                    }

                    // Dual cubic-Bezier encrypted Tailscale arcs (upper request arc + lower neural PCM stream arc)
                    val p0x = phoneCx + pw + 6.dp.toPx()
                    val p3x = gpuCx - 30.dp.toPx()
                    val upperP0y = phoneCy - 7.dp.toPx()
                    val upperC1x = w * 0.34f
                    val upperC1y = h * 0.08f
                    val upperC2x = w * 0.66f
                    val upperC2y = h * 0.08f
                    val upperP3y = gpuCy - 9.dp.toPx()

                    val lowerP0x = p3x
                    val lowerP0y = gpuCy + 10.dp.toPx()
                    val lowerC1x = w * 0.66f
                    val lowerC1y = h * 0.90f
                    val lowerC2x = w * 0.34f
                    val lowerC2y = h * 0.90f
                    val lowerP3x = p0x
                    val lowerP3y = phoneCy + 9.dp.toPx()

                    val upperArcPath = Path().apply {
                        moveTo(p0x, upperP0y)
                        cubicTo(upperC1x, upperC1y, upperC2x, upperC2y, p3x, upperP3y)
                    }
                    val lowerArcPath = Path().apply {
                        moveTo(lowerP0x, lowerP0y)
                        cubicTo(lowerC1x, lowerC1y, lowerC2x, lowerC2y, lowerP3x, lowerP3y)
                    }

                    // Center WireGuard / Tailscale mesh diamond shield
                    val shR = 12.dp.toPx()
                    val shieldPath = Path().apply {
                        moveTo(midCx, midCy - shR * 1.15f)
                        lineTo(midCx + shR, midCy - shR * 0.35f)
                        lineTo(midCx + shR * 0.72f, midCy + shR * 0.85f)
                        lineTo(midCx, midCy + shR * 1.20f)
                        lineTo(midCx - shR * 0.72f, midCy + shR * 0.85f)
                        lineTo(midCx - shR, midCy - shR * 0.35f)
                        close()
                    }

                    // Right 3D Isometric Multi-Core CUDA GPU Prism
                    val gx = 24.dp.toPx()
                    val gy = 13.dp.toPx()
                    val gz = 21.dp.toPx()
                    val gpuTopY = gpuCy - 6.dp.toPx()
                    val gpuTopFace = Path().apply {
                        moveTo(gpuCx, gpuTopY - gy)
                        lineTo(gpuCx + gx, gpuTopY)
                        lineTo(gpuCx, gpuTopY + gy)
                        lineTo(gpuCx - gx, gpuTopY)
                        close()
                    }
                    val gpuLeftFace = Path().apply {
                        moveTo(gpuCx - gx, gpuTopY)
                        lineTo(gpuCx, gpuTopY + gy)
                        lineTo(gpuCx, gpuTopY + gy + gz)
                        lineTo(gpuCx - gx, gpuTopY + gz)
                        close()
                    }
                    val gpuRightFace = Path().apply {
                        moveTo(gpuCx, gpuTopY + gy)
                        lineTo(gpuCx + gx, gpuTopY)
                        lineTo(gpuCx + gx, gpuTopY + gz)
                        lineTo(gpuCx, gpuTopY + gy + gz)
                        close()
                    }

                    val phoneHaloPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = RadialGradient(
                            phoneCx,
                            phoneCy,
                            38.dp.toPx(),
                            intArrayOf(
                                palette.accent.copy(alpha = if (palette.isDark) 0.28f else 0.18f).toArgb(),
                                Color.Transparent.toArgb()
                            ),
                            null,
                            Shader.TileMode.CLAMP
                        )
                    }
                    val gpuHaloPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = RadialGradient(
                            gpuCx,
                            gpuCy,
                            46.dp.toPx(),
                            intArrayOf(
                                palette.accentSecondary.copy(alpha = if (palette.isDark) 0.32f else 0.20f).toArgb(),
                                Color.Transparent.toArgb()
                            ),
                            null,
                            Shader.TileMode.CLAMP
                        )
                    }
                    val gridPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 0.75.dp.toPx()
                        color = palette.border.copy(alpha = if (palette.isDark) 0.38f else 0.50f).toArgb()
                    }
                    val phoneFacePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.surface.toArgb()
                    }
                    val phoneSidePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.highlightBg.toArgb()
                    }
                    val rimStrokePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.2.dp.toPx()
                        color = palette.playbackAccent.copy(alpha = 0.82f).toArgb()
                    }
                    val secStrokePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.2.dp.toPx()
                        color = palette.accentSecondary.copy(alpha = 0.80f).toArgb()
                    }
                    val arcUpperPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.4.dp.toPx()
                        color = (if (vpnActive) palette.accent else palette.textMuted).copy(alpha = 0.45f).toArgb()
                    }
                    val arcLowerPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.5.dp.toPx()
                        color = (if (linked) palette.accentSecondary else palette.textMuted).copy(alpha = 0.50f).toArgb()
                    }
                    val shieldFillPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = (if (vpnActive) palette.highlightBg else palette.surface).toArgb()
                    }
                    val shieldRimPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.STROKE
                        strokeWidth = 1.2.dp.toPx()
                        color = (if (vpnActive) palette.foilAccent else palette.badgeWarnFg).toArgb()
                    }
                    val gpuTopPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.surface.toArgb()
                    }
                    val gpuLeftPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.highlightBg.copy(alpha = 0.88f).toArgb()
                    }
                    val gpuRightPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.bg.copy(alpha = 0.85f).toArgb()
                    }
                    val tensorCorePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.FILL
                    }
                    val packetHaloPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.FILL
                    }
                    val packetCorePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        style = android.graphics.Paint.Style.FILL
                        color = (if (palette.isDark) Color.White else palette.text).toArgb()
                    }
                    val eqBarPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        strokeWidth = 2.dp.toPx()
                        strokeCap = android.graphics.Paint.Cap.ROUND
                        color = palette.foilAccent.toArgb()
                    }

                    val accentInt = palette.playbackAccent.toArgb()
                    val secondaryInt = palette.accentSecondary.toArgb()
                    val foilInt = palette.foilAccent.toArgb()

                    onDrawBehind {
                        val native = drawContext.canvas.nativeCanvas
                        val t = if (reducedMotion) 0.4f else shaderClock.timeSeconds()
                        val speed = if (isBusy) 1.35f else if (linked) 0.72f else 0.28f

                        // 1. Perspective floor grid & node ambient halos
                        native.drawPath(gridPath, gridPaint)
                        native.drawCircle(phoneCx, phoneCy, 36.dp.toPx(), phoneHaloPaint)
                        native.drawCircle(gpuCx, gpuCy, 44.dp.toPx(), gpuHaloPaint)

                        // 2. Dual Encrypted Tailscale Bezier Arcs
                        native.drawPath(upperArcPath, arcUpperPaint)
                        native.drawPath(lowerArcPath, arcLowerPaint)

                        // 3. Analytical Cubic-Bezier Streaming Data Pulses (ZERO allocations!)
                        if (vpnActive || isBusy) {
                            for (pkt in 0..1) {
                                val uReq = ((t * speed + pkt * 0.5f) % 1f).let { if (it < 0f) it + 1f else it }
                                val rx = evalCubicBezierPoint(uReq, p0x, upperC1x, upperC2x, p3x)
                                val ry = evalCubicBezierPoint(uReq, upperP0y, upperC1y, upperC2y, upperP3y)
                                packetHaloPaint.color = accentInt
                                packetHaloPaint.alpha = 95
                                native.drawCircle(rx, ry, 5.5.dp.toPx(), packetHaloPaint)
                                native.drawCircle(rx, ry, 2.2.dp.toPx(), packetCorePaint)

                                // Neural audio stream return pulses (GPU -> Phone)
                                val uStream = ((t * (speed * 1.15f) + pkt * 0.5f + 0.25f) % 1f).let {
                                    if (it < 0f) it + 1f else it
                                }
                                val sx = evalCubicBezierPoint(uStream, lowerP0x, lowerC1x, lowerC2x, lowerP3x)
                                val sy = evalCubicBezierPoint(uStream, lowerP0y, lowerC1y, lowerC2y, lowerP3y)
                                packetHaloPaint.color = secondaryInt
                                packetHaloPaint.alpha = 110
                                native.drawCircle(sx, sy, 6.dp.toPx(), packetHaloPaint)
                                native.drawCircle(sx, sy, 2.4.dp.toPx(), packetCorePaint)
                            }
                        }

                        // 4. Center WireGuard Shield Node
                        native.drawPath(shieldPath, shieldFillPaint)
                        native.drawPath(shieldPath, shieldRimPaint)
                        packetHaloPaint.color = foilInt
                        packetHaloPaint.alpha = if (vpnActive) 210 else 110
                        native.drawCircle(midCx, midCy, 3.dp.toPx(), packetHaloPaint)

                        // 5. Left 3D Android Phone Node + miniature live EQ bars
                        native.drawPath(phoneSidePath, phoneSidePaint)
                        native.drawPath(phoneFacePath, phoneFacePaint)
                        native.drawPath(phoneFacePath, rimStrokePaint)
                        for (b in -2..2) {
                            val bx = phoneCx + b * 4.2.dp.toPx()
                            val barAmp = (3.5f + 6.5f * (0.5f + 0.5f * sin(t * 4.2f + b * 1.1f))).dp.toPx()
                            native.drawLine(bx, phoneCy - barAmp, bx, phoneCy + barAmp, eqBarPaint)
                        }

                        // 6. Right 3D Isometric Multi-Core CUDA GPU Prism + 3x3 Tensor Core Matrix
                        native.drawPath(gpuLeftFace, gpuLeftPaint)
                        native.drawPath(gpuRightFace, gpuRightPaint)
                        native.drawPath(gpuTopFace, gpuTopPaint)
                        native.drawPath(gpuLeftFace, secStrokePaint)
                        native.drawPath(gpuRightFace, secStrokePaint)
                        native.drawPath(gpuTopFace, rimStrokePaint)

                        // Isometric 3x3 tensor core die projected onto top diamond face
                        for (ix in -1..1) {
                            for (iy in -1..1) {
                                val coreIdx = (ix + 1) * 3 + (iy + 1)
                                val isoX = gpuCx + (ix - iy) * (gx * 0.24f)
                                val isoY = gpuTopY + (ix + iy) * (gy * 0.24f)
                                val pulse = if (reducedMotion) {
                                    0.78f
                                } else {
                                    0.42f + 0.58f * (0.5f + 0.5f * cos(t * 3.6f - coreIdx * 0.65f))
                                }
                                tensorCorePaint.color = when (coreIdx % 3) {
                                    0 -> accentInt
                                    1 -> foilInt
                                    else -> secondaryInt
                                }
                                tensorCorePaint.alpha = (pulse * 245f).toInt().coerceIn(70, 250)
                                native.drawCircle(isoX, isoY, 2.3.dp.toPx(), tensorCorePaint)
                            }
                        }
                    }
                }
        )

        // Topology Node Legend Bar
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                text = stringResource(R.string.android_studio),
                fontSize = 9.5.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 1.0.sp,
                color = palette.accent,
                textAlign = TextAlign.Center,
                modifier = Modifier.weight(1f)
            )
            Text(
                text = when {
                    isBusy -> stringResource(R.string.tailscale_streaming)
                    linked -> stringResource(R.string.wireguard_encrypted)
                    vpnActive -> stringResource(R.string.tailnet_ready)
                    else -> stringResource(R.string.vpn_standby)
                },
                fontSize = 9.5.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 0.9.sp,
                color = if (vpnActive) palette.foilAccent else palette.badgeWarnFg,
                textAlign = TextAlign.Center,
                modifier = Modifier.weight(1f)
            )
            Text(
                text = stringResource(R.string.server_device_model, activeDeviceLabel, activeModelLabel),
                fontSize = 9.5.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 0.8.sp,
                color = palette.accentSecondary,
                textAlign = TextAlign.Center,
                modifier = Modifier.weight(1f)
            )
        }
    }
}

private fun evalCubicBezierPoint(u: Float, p0: Float, c1: Float, c2: Float, p3: Float): Float {
    val inv = 1f - u
    return inv * inv * inv * p0 +
        3f * inv * inv * u * c1 +
        3f * inv * u * u * c2 +
        u * u * u * p3
}

/**
 * 3D-Elevating Tactile Acoustic Voice Capsule replacing stock Material `FilterChip`.
 * Features spring Z-elevation, hit-point corner torque, `opticalGlassBevel`, and an
 * animated acoustic resonance dot on the active voice.
 */
@Composable
private fun AcousticVoiceCapsule(
    voice: String,
    selected: Boolean,
    shaderClock: ShaderTimeSource,
    reducedMotion: Boolean,
    onClick: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val lift = remember { Animatable(if (selected) 1f else 0f) }
    LaunchedEffect(selected, reducedMotion) {
        val target = if (selected) 1f else 0f
        if (reducedMotion) {
            lift.snapTo(target)
        } else {
            lift.animateTo(
                targetValue = target,
                animationSpec = spring(dampingRatio = 0.72f, stiffness = 290f)
            )
        }
    }

    val shape = CircleShape
    Row(
        modifier = Modifier
            .widthIn(min = 48.dp)
            .heightIn(min = 48.dp)
            .graphicsLayer {
                val p = lift.value
                if (!reducedMotion && p != 0f) {
                    cameraDistance = 12f * density
                    rotationX = -6f * p
                    val s = 1f + 0.045f * p
                    scaleX = s
                    scaleY = s
                    translationY = -2.dp.toPx() * p
                }
            }
            .settingsPress(
                pressedScale = 0.92f,
                onClick = onClick
            )
            .clip(shape)
            .background(if (selected) palette.highlightBg else palette.surface.copy(alpha = 0.85f))
            .border(
                width = if (selected) 1.4.dp else 1.dp,
                color = if (selected) palette.playbackAccent else palette.border,
                shape = shape
            )
            .then(
                if (selected) {
                    Modifier.opticalGlassBevel(
                        palette = palette,
                        cornerRadius = 18.dp,
                        timeProvider = shaderClock::timeSeconds
                    )
                } else {
                    Modifier
                }
            )
            .padding(horizontal = 13.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp)
    ) {
        // Animated Acoustic Resonance Dot (ZERO allocations in onDrawBehind!)
        Box(
            modifier = Modifier
                .size(10.dp)
                .drawWithCache {
                    val cx = size.width * 0.5f
                    val cy = size.height * 0.5f
                    val haloPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = palette.playbackAccent.copy(alpha = 0.36f).toArgb()
                    }
                    val corePaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        color = (if (selected) palette.playbackAccent else palette.textMuted.copy(alpha = 0.55f)).toArgb()
                    }
                    onDrawBehind {
                        val native = drawContext.canvas.nativeCanvas
                        if (selected) {
                            val pulse = if (reducedMotion) 1f else (0.75f + 0.25f * sin(shaderClock.timeSeconds() * 3.8f))
                            native.drawCircle(cx, cy, size.width * 0.5f * pulse, haloPaint)
                        }
                        native.drawCircle(cx, cy, size.width * 0.28f, corePaint)
                    }
                }
        )
        Text(
            text = voice,
            fontSize = 12.5.sp,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
            color = if (selected) palette.highlightFg else palette.text
        )
    }
}

/**
 * 3-Step Spatial Homelab Blueprint Card with glowing numbered badges and recessed
 * monospaced command pills (tap-to-copy enabled) replacing plain setup text.
 */
@Suppress("DEPRECATION")
@Composable
private fun SpatialHomelabBlueprintCard(
    reducedMotion: Boolean
) {
    val palette = LocalReaderPalette.current
    val clipboardManager = LocalClipboardManager.current
    val shape = RoundedCornerShape(22.dp)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .spatialStaggeredEntrance(index = 0, reducedMotion = reducedMotion)
            .clip(shape)
            .background(palette.surfaceAlt.copy(alpha = 0.78f))
            .border(1.dp, palette.glassBorder, shape)
            .opticalGlassBevel(palette = palette, cornerRadius = 22.dp)
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(
            text = stringResource(R.string.homelab_setup_title),
            fontSize = 10.5.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = 1.4.sp,
            color = palette.accent
        )

        HomelabBlueprintStepRow(
            stepNumber = "01",
            title = stringResource(R.string.homelab_start_hint),
            command = "./start-speech-server.sh",
            copyable = true,
            onCopy = { clipboardManager.setText(AnnotatedString("./start-speech-server.sh")) }
        )
        HomelabBlueprintStepRow(
            stepNumber = "02",
            title = stringResource(R.string.homelab_tunnel_hint),
            command = "tailscale serve --bg http://127.0.0.1:8765",
            copyable = true,
            onCopy = { clipboardManager.setText(AnnotatedString("tailscale serve --bg http://127.0.0.1:8765")) }
        )
        HomelabBlueprintStepRow(
            stepNumber = "03",
            title = stringResource(R.string.homelab_url_instructions),
            command = "https://<host>.<tailnet>.ts.net",
            copyable = false,
            onCopy = {}
        )
    }
}

@Composable
private fun HomelabBlueprintStepRow(
    stepNumber: String,
    title: String,
    command: String,
    copyable: Boolean,
    onCopy: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val pillShape = RoundedCornerShape(10.dp)

    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(11.dp)
    ) {
        // Glowing Numbered Badge
        Box(
            modifier = Modifier
                .size(26.dp)
                .clip(CircleShape)
                .background(palette.highlightBg)
                .border(1.dp, palette.playbackAccent.copy(alpha = 0.65f), CircleShape),
            contentAlignment = Alignment.Center
        ) {
            Text(
                text = stepNumber,
                fontSize = 10.5.sp,
                fontWeight = FontWeight.Bold,
                color = palette.playbackAccent
            )
        }

        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(5.dp)
        ) {
            Text(
                text = title,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.text,
                lineHeight = 16.5.sp
            )
            // Recessed Monospaced Command Pill
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .then(
                        if (copyable) {
                            Modifier
                                .heightIn(min = 48.dp)
                                .settingsPress(pressedScale = 0.96f, onClick = onCopy)
                        } else {
                            Modifier
                        }
                    )
                    .clip(pillShape)
                    .background(palette.bg.copy(alpha = if (palette.isDark) 0.65f else 0.78f))
                    .border(1.dp, palette.border, pillShape)
                    .padding(horizontal = 10.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = command,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 11.5.sp,
                    color = palette.playbackAccent,
                    lineHeight = 16.sp,
                    modifier = Modifier.weight(1f)
                )
                if (copyable) {
                    Spacer(Modifier.width(6.dp))
                    Icon(
                        imageVector = Icons.Rounded.ContentCopy,
                        contentDescription = stringResource(R.string.copy_command),
                        tint = palette.textMuted,
                        modifier = Modifier.size(13.dp)
                    )
                }
            }
        }
    }
}

/**
 * Animated Download / GPU Activation Progress Ribbon with zero-allocation Matrix shimmer.
 */
@Composable
private fun HolographicInstallRibbonCard(
    phase: String?,
    percent: Int,
    determinateFraction: Float,
    shaderClock: ShaderTimeSource
) {
    val palette = LocalReaderPalette.current
    val label = when (phase) {
        "downloading" -> if (percent in 0..100) {
            stringResource(R.string.model_download_progress, percent)
        } else {
            stringResource(R.string.model_downloading)
        }
        "testing" -> stringResource(R.string.model_testing)
        else -> stringResource(R.string.model_loading)
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(palette.surfaceAlt)
            .border(1.dp, palette.glassBorder, RoundedCornerShape(16.dp))
            .opticalGlassBevel(palette = palette, cornerRadius = 16.dp)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Text(label, fontSize = 13.sp, color = palette.text, fontWeight = FontWeight.SemiBold)

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(8.dp)
                .clip(CircleShape)
                .background(palette.border)
                .drawWithCache {
                    val shimmerMatrix = Matrix()
                    val ribbonGrad = LinearGradient(
                        0f,
                        0f,
                        size.width.coerceAtLeast(1f) * 0.65f,
                        0f,
                        intArrayOf(
                            palette.playbackAccent.toArgb(),
                            palette.auroraSecondary.toArgb(),
                            Color.White.copy(alpha = 0.85f).toArgb(),
                            palette.playbackAccent.toArgb()
                        ),
                        floatArrayOf(0f, 0.45f, 0.72f, 1f),
                        Shader.TileMode.REPEAT
                    )
                    val ribbonPaint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply {
                        shader = ribbonGrad
                    }

                    onDrawBehind {
                        val t = shaderClock.timeSeconds()
                        shimmerMatrix.reset()
                        shimmerMatrix.setTranslate(t * size.width * 0.75f, 0f)
                        ribbonGrad.setLocalMatrix(shimmerMatrix)

                        val native = drawContext.canvas.nativeCanvas
                        if (determinateFraction >= 0f) {
                            val fillW = (size.width * determinateFraction).coerceAtLeast(6.dp.toPx())
                            native.drawRect(0f, 0f, fillW, size.height, ribbonPaint)
                        } else {
                            val phaseNorm = (t * 0.7f) % 1f
                            val segW = size.width * 0.42f
                            val startX = -segW + phaseNorm * (size.width + segW)
                            native.drawRect(
                                startX.coerceAtLeast(0f),
                                0f,
                                (startX + segW).coerceAtMost(size.width),
                                size.height,
                                ribbonPaint
                            )
                        }
                    }
                }
        )
    }
}

@Composable
private fun CatalogModelRow(
    item: CatalogModel,
    index: Int,
    isActive: Boolean,
    enabled: Boolean,
    reducedMotion: Boolean,
    onClick: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val shape = RoundedCornerShape(15.dp)
    AdaptiveSettingsActions(
        minInlineWidth = 310.dp,
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .spatialStaggeredEntrance(index = index, reducedMotion = reducedMotion)
            .settingsPress(
                enabled = enabled,
                pressedScale = 0.965f,
                onClick = onClick
            )
            .clip(shape)
            .background(if (isActive) palette.highlightBg else palette.surfaceAlt)
            .border(
                width = if (isActive) 1.6.dp else 1.dp,
                color = if (isActive) palette.playbackAccent else palette.border,
                shape = shape
            )
            .then(
                if (isActive) {
                    Modifier.opticalGlassBevel(palette = palette, cornerRadius = 15.dp)
                } else {
                    Modifier
                }
            )
            .padding(horizontal = 12.dp, vertical = 11.dp)
    ) {
        val scoreHigh = item.runScore >= 80
        val scoreBg = if (scoreHigh) palette.badgeOkBg else palette.badgeWarnBg
        val scoreFg = if (scoreHigh) palette.badgeOkFg else palette.badgeWarnFg

        Row(
            modifier = Modifier.weight(1f),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Column(
                modifier = Modifier
                    .widthIn(max = 92.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(scoreBg)
                    .border(1.dp, scoreFg.copy(alpha = 0.35f), RoundedCornerShape(10.dp))
                    .padding(horizontal = 8.dp, vertical = 5.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text(
                    text = stringResource(R.string.model_score, item.runScore),
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                    color = scoreFg,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = item.runFitLabel,
                    fontSize = 9.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = scoreFg,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = item.name,
                    fontSize = 13.5.sp,
                    fontWeight = if (isActive) FontWeight.Bold else FontWeight.SemiBold,
                    color = if (isActive) palette.highlightFg else palette.text,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = stringResource(R.string.model_release, item.releaseDate, item.sizeMb),
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    color = palette.textMuted,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = item.id,
                    fontSize = 10.5.sp,
                    color = palette.textMuted,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
        Text(
            text = when {
                isActive -> stringResource(R.string.active)
                item.installed -> stringResource(R.string.downloaded)
                else -> stringResource(R.string.download)
            },
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
            color = when {
                isActive -> palette.playbackAccent
                item.installed -> palette.badgeOkFg
                else -> palette.accent
            },
            modifier = Modifier
                .clip(CircleShape)
                .background(palette.surface.copy(alpha = 0.65f))
                .padding(horizontal = 9.dp, vertical = 4.dp)
        )
    }
}
