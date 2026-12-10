package com.phonon.reader.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.CloudDone
import androidx.compose.material.icons.rounded.CloudDownload
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.VpnKey
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.phonon.reader.model.CatalogModel
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.ui.ServerUiState
import com.phonon.reader.ui.theme.LocalReaderPalette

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
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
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
        if (q.isEmpty()) serverState.catalog
        else serverState.catalog.filter {
            it.name.lowercase().contains(q) || it.id.lowercase().contains(q)
        }
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = palette.surface,
        contentColor = palette.text
    ) {
        LazyColumn(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .imePadding(),
            contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 4.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            // Header + Tailscale VPN indicator
            item(key = "header") {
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
                                fontSize = 19.sp,
                                fontWeight = FontWeight.Bold,
                                color = palette.text
                            )
                            Text(
                                text = "Runs audio.cpp or Python TTS over Tailscale",
                                fontSize = 12.sp,
                                color = palette.textMuted
                            )
                        }
                    }

                    Row(
                        modifier = Modifier
                            .clip(RoundedCornerShape(50))
                            .background(if (serverState.vpnActive) palette.badgeOkBg else palette.badgeWarnBg)
                            .clickable { onRefreshVpn() }
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.VpnKey,
                            contentDescription = null,
                            tint = if (serverState.vpnActive) palette.badgeOkFg else palette.badgeWarnFg,
                            modifier = Modifier.size(13.dp)
                        )
                        Text(
                            text = if (serverState.vpnActive) "VPN On" else "VPN Off",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = if (serverState.vpnActive) palette.badgeOkFg else palette.badgeWarnFg
                        )
                    }
                }
            }

            // URL Input
            item(key = "url-input") {
                OutlinedTextField(
                    value = urlInput,
                    onValueChange = { urlInput = it },
                    modifier = Modifier.fillMaxWidth(),
                    label = { Text("Tailscale Server URL") },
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
                        focusedTextColor = palette.text,
                        unfocusedTextColor = palette.text,
                        focusedLabelColor = palette.accent,
                        unfocusedLabelColor = palette.textMuted
                    ),
                    shape = RoundedCornerShape(14.dp)
                )
            }

            // Action Buttons
            item(key = "actions") {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Button(
                        onClick = { onTestAndListModels(urlInput) },
                        enabled = !serverState.isTesting && !serverState.isConfiguringModel && urlInput.isNotBlank(),
                        modifier = Modifier.weight(1f),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = palette.accent,
                            contentColor = palette.accentFg
                        ),
                        shape = RoundedCornerShape(12.dp)
                    ) {
                        if (serverState.isTesting) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = palette.accentFg
                            )
                            Spacer(Modifier.width(8.dp))
                            Text("Connecting…")
                        } else {
                            Icon(Icons.Rounded.Refresh, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text("List Models", fontWeight = FontWeight.SemiBold)
                        }
                    }

                    OutlinedButton(
                        onClick = { onSelectModel(urlInput, customModelInput) },
                        enabled = !serverState.isTesting && !serverState.isConfiguringModel && urlInput.isNotBlank(),
                        modifier = Modifier.weight(1f),
                        shape = RoundedCornerShape(12.dp)
                    ) {
                        Text(
                            text = if (customModelInput.isBlank()) "Use Default" else "Activate Model",
                            color = palette.text,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }
            }

            // Live Model Download / Loading Progress
            if (serverState.isConfiguringModel) {
                item(key = "progress") {
                    val prog = serverState.installProgress
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(palette.surfaceAlt)
                            .padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        val label = when (prog?.phase) {
                            "downloading" -> if (prog.percent in 0..100) {
                                "Downloading GGUF model on homelab (${prog.percent}%)…"
                            } else {
                                "Downloading model on homelab…"
                            }
                            "testing" -> "Testing homelab speech synthesis…"
                            else -> "Loading model into homelab GPU…"
                        }
                        Text(label, fontSize = 13.sp, color = palette.text, fontWeight = FontWeight.Medium)
                        if (prog != null && prog.percent in 0..100) {
                            LinearProgressIndicator(
                                progress = { prog.percent / 100f },
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(6.dp)
                                    .clip(RoundedCornerShape(3.dp)),
                                color = palette.playbackAccent,
                                trackColor = palette.border
                            )
                        } else {
                            LinearProgressIndicator(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(6.dp)
                                    .clip(RoundedCornerShape(3.dp)),
                                color = palette.playbackAccent,
                                trackColor = palette.border
                            )
                        }
                    }
                }
            }

            // Error Feedback
            serverState.errorMessage?.let { err ->
                item(key = "error") {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(palette.badgeWarnBg)
                            .padding(12.dp)
                    ) {
                        Text(err, fontSize = 13.sp, color = palette.badgeWarnFg, lineHeight = 18.sp)
                    }
                }
            }

            // Status Feedback
            serverState.statusMessage?.let { msg ->
                if (serverState.errorMessage == null) {
                    item(key = "status") {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(palette.badgeOkBg)
                                .padding(12.dp)
                        ) {
                            Text(msg, fontSize = 13.sp, color = palette.badgeOkFg)
                        }
                    }
                }
            }

            // Active Model Summary + Compact Horizontal Voice Picker
            if (preferences.speechModel.repo.isNotBlank()) {
                item(key = "active-model") {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(palette.surfaceAlt)
                            .border(1.dp, palette.border, RoundedCornerShape(12.dp))
                            .padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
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
                                fontWeight = FontWeight.SemiBold,
                                color = palette.text,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f)
                            )
                            if (preferences.speechModel.device.isNotBlank()) {
                                Text(
                                    text = preferences.speechModel.device.uppercase(),
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = palette.accent
                                )
                            }
                        }

                        if (preferences.speechModel.voices.size > 1) {
                            Text(
                                text = "Voice (${preferences.speechModel.voices.size} available)",
                                fontSize = 12.sp,
                                color = palette.textMuted
                            )
                            LazyRow(
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                items(preferences.speechModel.voices, key = { it }) { voice ->
                                    val selected = preferences.voice == voice
                                    FilterChip(
                                        selected = selected,
                                        onClick = { onSelectVoice(voice) },
                                        label = { Text(voice, fontSize = 12.sp) },
                                        colors = FilterChipDefaults.filterChipColors(
                                            selectedContainerColor = palette.playbackAccent.copy(alpha = 0.25f),
                                            selectedLabelColor = palette.text
                                        )
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // Server Model Catalog (Installed + Downloadable audio.cpp GGUFs)
            if (serverState.catalog.isNotEmpty()) {
                item(key = "catalog-divider") {
                    HorizontalDivider(color = palette.border)
                }
                item(key = "catalog-search") {
                    OutlinedTextField(
                        value = catalogSearch,
                        onValueChange = { catalogSearch = it },
                        modifier = Modifier.fillMaxWidth(),
                        placeholder = { Text("Filter ${serverState.catalog.size} homelab TTS models…") },
                        leadingIcon = { Icon(Icons.Rounded.Search, contentDescription = null) },
                        singleLine = true,
                        shape = RoundedCornerShape(12.dp),
                        colors = OutlinedTextFieldDefaults.colors(
                            focusedBorderColor = palette.accent,
                            unfocusedBorderColor = palette.border,
                            focusedTextColor = palette.text,
                            unfocusedTextColor = palette.text
                        )
                    )
                }

                items(filteredCatalog, key = { it.id }) { item ->
                    CatalogModelRow(
                        item = item,
                        isActive = preferences.speechModel.repo == item.id,
                        enabled = !serverState.isConfiguringModel,
                        onClick = {
                            customModelInput = item.id
                            onSelectModel(urlInput, item.id)
                        }
                    )
                }
            } else {
                item(key = "setup-hint") {
                    Text(
                        text = "On your homelab Linux GPU box:\n1. ./start-speech-server.sh\n2. tailscale serve --bg http://127.0.0.1:8765\n3. Paste the https://<host>.<tailnet>.ts.net URL above and tap List Models.",
                        fontSize = 12.sp,
                        color = palette.textMuted,
                        lineHeight = 18.sp
                    )
                }
            }
        }
    }
}

@Composable
private fun CatalogModelRow(
    item: CatalogModel,
    isActive: Boolean,
    enabled: Boolean,
    onClick: () -> Unit
) {
    val palette = LocalReaderPalette.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(if (isActive) palette.highlightBg else palette.surfaceAlt)
            .border(
                width = 1.dp,
                color = if (isActive) palette.playbackAccent else palette.border,
                shape = RoundedCornerShape(12.dp)
            )
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Box(
            modifier = Modifier
                .size(30.dp)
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
                modifier = Modifier.size(16.dp)
            )
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = item.name,
                fontSize = 13.sp,
                fontWeight = if (isActive) FontWeight.Bold else FontWeight.Medium,
                color = palette.text,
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
            fontWeight = FontWeight.SemiBold,
            color = when {
                isActive -> palette.playbackAccent
                item.installed -> palette.badgeOkFg
                else -> palette.accent
            }
        )
    }
}
