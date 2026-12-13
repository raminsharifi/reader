package com.phonon.reader.ui.components

import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Shader
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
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
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.phonon.reader.model.CatalogModel
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.ui.ServerUiState
import com.phonon.reader.ui.motion.spatialStaggeredEntrance
import com.phonon.reader.ui.motion.tactile3DPress
import com.phonon.reader.ui.shaders.AcousticOrbMode
import com.phonon.reader.ui.shaders.LocalSystemMotionScale
import com.phonon.reader.ui.shaders.ShaderTimeSource
import com.phonon.reader.ui.shaders.harmonicAcousticOrb
import com.phonon.reader.ui.shaders.opticalGlassBevel
import com.phonon.reader.ui.shaders.rememberPhononShaderClock
import com.phonon.reader.ui.theme.LocalReaderPalette
import kotlinx.coroutines.delay
import kotlin.math.sin

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ServerSettingsSheet(
    preferences: ReaderPreferences,
    serverState: ServerUiState,
    onDismiss: () -> Unit,
    onRefreshVpn: () -> Unit,
    onTestAndListModels: (String) -> Unit,
    onSelectModel: (url: String, modelId: String) -> Unit,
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
    val clock = rememberPhononShaderClock(
        active = !reducedMotion && (
            isSheetEntranceAwake ||
                serverState.isTesting ||
                serverState.isConfiguringModel ||
                serverState.installProgress != null
            )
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

    val filteredCatalog = remember(serverState.catalog, catalogSearch) {
        val q = catalogSearch.trim().lowercase()
        if (q.isEmpty()) {
            serverState.catalog
        } else {
            serverState.catalog.filter {
                it.name.lowercase().contains(q) || it.id.lowercase().contains(q)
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
            // Header + Live 3D Tailscale VPN Beacon
            item(key = "header", contentType = "server_header") {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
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
                                text = "Homelab Speech Server",
                                fontFamily = FontFamily.Serif,
                                fontSize = 20.sp,
                                fontWeight = FontWeight.Bold,
                                color = palette.text
                            )
                            Text(
                                text = "Streams audio.cpp GGUF & FastAPI TTS over Tailscale",
                                fontSize = 12.sp,
                                color = palette.textMuted
                            )
                        }
                    }

                    val beaconPrimary = if (serverState.vpnActive) Color(0xFF10B981) else Color(0xFFF59E0B)
                    val beaconSecondary = if (serverState.vpnActive) Color(0xFF38BDF8) else Color(0xFFFDE68A)
                    Row(
                        modifier = Modifier
                            .tactile3DPress(onClick = onRefreshVpn)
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
                            text = if (serverState.vpnActive) "Tailscale On" else "VPN Off",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = if (serverState.vpnActive) palette.badgeOkFg else palette.badgeWarnFg
                        )
                    }
                }
            }

            // URL Input Well
            item(key = "url-input", contentType = "url_input") {
                OutlinedTextField(
                    value = urlInput,
                    onValueChange = { urlInput = it },
                    modifier = Modifier.fillMaxWidth(),
                    label = { Text("Tailscale Homelab URL") },
                    placeholder = { Text("https://homelab.tailnet.ts.net or http://100.x.y.z:8765") },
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

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .tactile3DPress(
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
                            Text("Connecting…", color = fg, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                        } else {
                            Icon(Icons.Rounded.Refresh, contentDescription = null, tint = fg, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("List Models", color = fg, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                        }
                    }

                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = 48.dp)
                            .tactile3DPress(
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
                            text = if (customModelInput.isBlank()) "Use Default" else "Activate Model",
                            color = if (actionsEnabled) palette.text else palette.textMuted,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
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
                        Row(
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
                                text = "Active: ${preferences.speechModel.repo}",
                                fontSize = 13.sp,
                                fontWeight = FontWeight.Bold,
                                color = palette.text,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f)
                            )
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
                                text = "Select Neural Voice (${preferences.speechModel.voices.size} acoustic profiles)",
                                fontSize = 12.sp,
                                color = palette.textMuted
                            )
                            LazyRow(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                contentPadding = PaddingValues(horizontal = 4.dp, vertical = 10.dp)
                            ) {
                                items(
                                    items = preferences.speechModel.voices,
                                    key = { it },
                                    contentType = { "voice_capsule" }
                                ) { voice ->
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
                        placeholder = { Text("Filter ${serverState.catalog.size} homelab TTS models…") },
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
            .tactile3DPress(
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
            text = "HOMELAB GPU QUICK-START BLUEPRINT",
            fontSize = 10.5.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = 1.4.sp,
            color = palette.accent
        )

        HomelabBlueprintStepRow(
            stepNumber = "01",
            title = "Start local neural speech server on your Linux GPU box",
            command = "./start-speech-server.sh",
            copyable = true,
            onCopy = { clipboardManager.setText(AnnotatedString("./start-speech-server.sh")) }
        )
        HomelabBlueprintStepRow(
            stepNumber = "02",
            title = "Expose privately over Tailscale HTTPS tunnel",
            command = "tailscale serve --bg http://127.0.0.1:8765",
            copyable = true,
            onCopy = { clipboardManager.setText(AnnotatedString("tailscale serve --bg http://127.0.0.1:8765")) }
        )
        HomelabBlueprintStepRow(
            stepNumber = "03",
            title = "Paste your Tailnet URL above and tap List Models",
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
                            Modifier.tactile3DPress(pressedScale = 0.96f, onClick = onCopy)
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
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                if (copyable) {
                    Spacer(Modifier.width(6.dp))
                    Icon(
                        imageVector = Icons.Rounded.ContentCopy,
                        contentDescription = "Copy command",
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
            "Downloading GGUF weights on homelab ($percent%)…"
        } else {
            "Downloading GGUF model on homelab…"
        }
        "testing" -> "Verifying homelab neural speech synthesis…"
        else -> "Loading model into homelab GPU VRAM…"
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
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .spatialStaggeredEntrance(index = index, reducedMotion = reducedMotion)
            .tactile3DPress(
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
            .padding(horizontal = 12.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Box(
            modifier = Modifier
                .size(32.dp)
                .clip(CircleShape)
                .background(if (item.installed) palette.badgeOkBg else palette.surface),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = when {
                    isActive -> Icons.Rounded.CheckCircle
                    item.installed -> Icons.Rounded.CloudDone
                    else -> Icons.Rounded.CloudDownload
                },
                contentDescription = null,
                tint = when {
                    isActive -> palette.playbackAccent
                    item.installed -> palette.badgeOkFg
                    else -> palette.textMuted
                },
                modifier = Modifier.size(17.dp)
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
                text = item.id,
                fontSize = 11.sp,
                color = palette.textMuted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
        Text(
            text = when {
                isActive -> "Active"
                item.installed -> "Cached"
                else -> "Download"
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
