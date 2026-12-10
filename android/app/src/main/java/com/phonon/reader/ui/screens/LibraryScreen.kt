package com.phonon.reader.ui.screens

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoStories
import androidx.compose.material.icons.rounded.Bookmark
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.automirrored.rounded.Notes
import androidx.compose.material.icons.rounded.PictureAsPdf
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.LibraryEntry
import com.phonon.reader.model.ReaderPreferences
import com.phonon.reader.ui.ServerUiState
import com.phonon.reader.ui.theme.LocalReaderPalette
import java.io.File

@Composable
fun LibraryScreen(
    preferences: ReaderPreferences,
    recentEntries: List<LibraryEntry>,
    serverState: ServerUiState,
    isLoadingDocument: Boolean,
    bannerMessage: String?,
    coverFileProvider: (LibraryEntry) -> File?,
    onOpenFilePicker: () -> Unit,
    onOpenQuickRead: () -> Unit,
    onOpenServerSettings: () -> Unit,
    onOpenEntry: (LibraryEntry) -> Unit,
    onDeleteEntry: (LibraryEntry) -> Unit,
    onDismissBanner: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val serverConfigured = preferences.speechBackendUrl.isNotBlank()

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.bg)
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        // Top Header
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(40.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(palette.surfaceAlt)
                        .border(1.dp, palette.border, RoundedCornerShape(12.dp)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Rounded.GraphicEq,
                        contentDescription = null,
                        tint = palette.playbackAccent,
                        modifier = Modifier.size(22.dp)
                    )
                }
                Column {
                    Text(
                        text = "Phonon Reader",
                        fontSize = 22.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.text
                    )
                    Text(
                        text = "Homelab TTS over Tailscale",
                        fontSize = 12.sp,
                        color = palette.textMuted
                    )
                }
            }

            IconButton(onClick = onOpenServerSettings) {
                Icon(
                    imageVector = Icons.Rounded.Settings,
                    contentDescription = "Server Settings",
                    tint = palette.text
                )
            }
        }

        // Tailscale Homelab Status Card
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .clip(RoundedCornerShape(16.dp))
                .background(if (serverConfigured) palette.surface else palette.badgeWarnBg)
                .border(
                    width = 1.dp,
                    color = if (serverConfigured) palette.border else palette.badgeWarnFg.copy(alpha = 0.4f),
                    shape = RoundedCornerShape(16.dp)
                )
                .clickable(onClick = onOpenServerSettings)
                .padding(14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Box(
                modifier = Modifier
                    .size(38.dp)
                    .clip(CircleShape)
                    .background(if (serverConfigured) palette.badgeOkBg else palette.surface),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.Dns,
                    contentDescription = null,
                    tint = if (serverConfigured) palette.badgeOkFg else palette.badgeWarnFg,
                    modifier = Modifier.size(20.dp)
                )
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = if (serverConfigured) {
                        preferences.speechModel.repo.ifBlank { "Tailscale Server Configured" }
                    } else {
                        "Connect Tailscale Homelab Server"
                    },
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = if (serverConfigured) palette.text else palette.badgeWarnFg,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = if (serverConfigured) {
                        val device = preferences.speechModel.device.takeIf { it.isNotBlank() }?.uppercase()
                        val vpnLabel = if (serverState.vpnActive) "Tailscale VPN active" else "Check Tailscale VPN"
                        listOfNotNull(device, preferences.speechBackendUrl, vpnLabel).joinToString(" · ")
                    } else {
                        "Tap to set your https://<host>.ts.net URL and select a GPU TTS model"
                    },
                    fontSize = 12.sp,
                    color = if (serverConfigured) palette.textMuted else palette.badgeWarnFg.copy(alpha = 0.85f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }

        Spacer(Modifier.height(14.dp))

        // Quick Action Tiles (Open EPUB/PDF + Quick Read)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            ActionTile(
                title = "Open EPUB / PDF",
                subtitle = "From device storage",
                icon = Icons.Rounded.FolderOpen,
                accentTint = palette.accent,
                onClick = onOpenFilePicker,
                modifier = Modifier.weight(1f)
            )
            ActionTile(
                title = "Quick Read",
                subtitle = "Paste text or article",
                icon = Icons.AutoMirrored.Rounded.Notes,
                accentTint = palette.playbackAccent,
                onClick = onOpenQuickRead,
                modifier = Modifier.weight(1f)
            )
        }

        // Error / Status Banner
        if (!bannerMessage.isNullOrBlank()) {
            Spacer(Modifier.height(12.dp))
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(palette.badgeWarnBg)
                    .clickable(onClick = onDismissBanner)
                    .padding(12.dp)
            ) {
                Text(bannerMessage, fontSize = 13.sp, color = palette.badgeWarnFg)
            }
        }

        if (isLoadingDocument) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(24.dp),
                contentAlignment = Alignment.Center
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(22.dp),
                        strokeWidth = 2.5.dp,
                        color = palette.accent
                    )
                    Text("Parsing document…", fontSize = 14.sp, color = palette.textMuted)
                }
            }
        }

        Spacer(Modifier.height(18.dp))

        Text(
            text = "Library",
            fontSize = 16.sp,
            fontWeight = FontWeight.Bold,
            color = palette.text,
            modifier = Modifier.padding(horizontal = 20.dp, vertical = 4.dp)
        )

        if (recentEntries.isEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 32.dp),
                contentAlignment = Alignment.Center
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.AutoStories,
                        contentDescription = null,
                        tint = palette.textMuted.copy(alpha = 0.5f),
                        modifier = Modifier.size(56.dp)
                    )
                    Text(
                        text = "Your library is empty",
                        fontSize = 17.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.text
                    )
                    Text(
                        text = "Open an EPUB book or PDF paper, or share any web article to Phonon Reader to narrate it with your homelab GPU.",
                        fontSize = 13.sp,
                        color = palette.textMuted,
                        lineHeight = 19.sp
                    )
                }
            }
        } else {
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(horizontal = 20.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                items(recentEntries, key = { it.uriString }) { entry ->
                    LibraryItemCard(
                        entry = entry,
                        coverFile = coverFileProvider(entry),
                        onClick = { onOpenEntry(entry) },
                        onDelete = { onDeleteEntry(entry) }
                    )
                }
            }
        }
    }
}

@Composable
private fun ActionTile(
    title: String,
    subtitle: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    accentTint: androidx.compose.ui.graphics.Color,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val palette = LocalReaderPalette.current
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(16.dp))
            .background(palette.surface)
            .border(1.dp, palette.border, RoundedCornerShape(16.dp))
            .clickable(onClick = onClick)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = accentTint,
            modifier = Modifier.size(24.dp)
        )
        Column {
            Text(title, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = palette.text)
            Text(subtitle, fontSize = 11.sp, color = palette.textMuted)
        }
    }
}

@Composable
private fun LibraryItemCard(
    entry: LibraryEntry,
    coverFile: File?,
    onClick: () -> Unit,
    onDelete: () -> Unit
) {
    val palette = LocalReaderPalette.current
    val coverBitmap = remember(coverFile?.absolutePath) {
        coverFile?.takeIf { it.exists() }?.let {
            runCatching { BitmapFactory.decodeFile(it.absolutePath)?.asImageBitmap() }.getOrNull()
        }
    }

    val progress = if (entry.totalSections > 0) {
        ((entry.lastSectionIndex + 1).toFloat() / entry.totalSections.toFloat()).coerceIn(0f, 1f)
    } else 0f

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(palette.surface)
            .border(1.dp, palette.border, RoundedCornerShape(16.dp))
            .clickable(onClick = onClick)
            .padding(12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // Cover thumbnail or format icon
        Box(
            modifier = Modifier
                .size(width = 48.dp, height = 66.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(palette.surfaceAlt),
            contentAlignment = Alignment.Center
        ) {
            if (coverBitmap != null) {
                Image(
                    bitmap = coverBitmap,
                    contentDescription = entry.title,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize()
                )
            } else {
                Icon(
                    imageVector = when (entry.format) {
                        DocumentFormat.EPUB -> Icons.Rounded.AutoStories
                        DocumentFormat.PDF -> Icons.Rounded.PictureAsPdf
                        DocumentFormat.TEXT -> Icons.Rounded.Description
                    },
                    contentDescription = null,
                    tint = palette.accent,
                    modifier = Modifier.size(24.dp)
                )
            }
        }

        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Text(
                text = entry.title,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.text,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
            Text(
                text = entry.author,
                fontSize = 12.sp,
                color = palette.textMuted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    text = entry.format.name,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.badgeOkFg,
                    modifier = Modifier
                        .clip(RoundedCornerShape(4.dp))
                        .background(palette.badgeOkBg)
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                )
                val unit = if (entry.format == DocumentFormat.PDF) "Page" else "Ch"
                Text(
                    text = "$unit ${entry.lastSectionIndex + 1}/${entry.totalSections.coerceAtLeast(1)}",
                    fontSize = 11.sp,
                    color = palette.textMuted
                )
                if (entry.bookmarks.isNotEmpty()) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(
                            Icons.Rounded.Bookmark,
                            contentDescription = null,
                            tint = palette.playbackAccent,
                            modifier = Modifier.size(12.dp)
                        )
                        Text(
                            text = "${entry.bookmarks.size}",
                            fontSize = 11.sp,
                            color = palette.textMuted
                        )
                    }
                }
            }
            LinearProgressIndicator(
                progress = { progress },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(3.dp)
                    .clip(RoundedCornerShape(2.dp)),
                color = palette.playbackAccent,
                trackColor = palette.border
            )
        }

        IconButton(onClick = onDelete) {
            Icon(
                imageVector = Icons.Rounded.DeleteOutline,
                contentDescription = "Remove from library",
                tint = palette.textMuted
            )
        }
    }
}
