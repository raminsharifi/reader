package com.phonon.reader.ui.screens

import android.graphics.BitmapFactory
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.text.font.FontFamily
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.sin
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoStories
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Description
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

    var removal by remember { mutableStateOf<LibraryEntry?>(null) }
    removal?.let { entry ->
        AlertDialog(
            onDismissRequest = { removal = null },
            title = { Text("Remove from library?") },
            text = { Text("This deletes the app’s copy of “${entry.title}”, its saved position and bookmarks.") },
            confirmButton = {
                TextButton(onClick = { removal = null; onDeleteEntry(entry) }) {
                    Text("Remove", color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = { removal = null }) { Text("Cancel") } }
        )
    }

    Box(Modifier.fillMaxSize().background(palette.bg).statusBarsPadding().navigationBarsPadding(),
        contentAlignment = Alignment.TopCenter
    ) {
        LazyColumn(
            modifier = Modifier.widthIn(max = 720.dp).fillMaxSize(),
            contentPadding = PaddingValues(horizontal = 20.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            item {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Rounded.GraphicEq, null, tint = palette.accent)
                            Text(" PHONON", color = palette.accent, fontSize = 12.sp,
                                fontWeight = FontWeight.Bold, letterSpacing = 2.sp)
                        }
                        Text("Library", fontFamily = FontFamily.Serif, fontSize = 38.sp,
                            color = palette.text)
                    }
                    IconButton(onClick = onOpenServerSettings,
                        modifier = Modifier.background(palette.surfaceAlt, CircleShape)) {
                        Icon(Icons.Rounded.Settings, "Server settings", tint = palette.text)
                    }
                }
            }
            item {
                val featured = recentEntries.firstOrNull()
                Column(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp))
                        .background(Brush.linearGradient(listOf(palette.highlightBg, palette.surface)))
                        .clickable {
                            if (featured == null) onOpenFilePicker() else onOpenEntry(featured)
                        }.padding(20.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(if (featured == null) "GET STARTED" else "CONTINUE READING",
                            modifier = Modifier.weight(1f), letterSpacing = 1.4.sp,
                            fontSize = 12.sp, fontWeight = FontWeight.Bold, color = palette.highlightFg)
                        Canvas(Modifier.size(88.dp, 34.dp)) {
                            val step = size.width / 23
                            repeat(23) { i ->
                                val h = size.height * (0.06f + 0.39f * kotlin.math.abs(
                                    sin(i * 0.48f) * sin(i * 0.21f)))
                                val x = (i + 0.5f) * step
                                drawLine(palette.highlightFg, Offset(x, center.y - h),
                                    Offset(x, center.y + h), step * 0.55f, StrokeCap.Round)
                            }
                        }
                    }
                    if (featured == null) {
                        Text("What would you like to hear?", fontSize = 28.sp, lineHeight = 34.sp,
                            fontFamily = FontFamily.Serif, color = palette.text)
                        Text("Open a book, paste text, or share an article to Phonon.",
                            fontSize = 15.sp, lineHeight = 22.sp, color = palette.text)
                    } else {
                        LibraryItemCard(featured, coverFileProvider(featured),
                            { onOpenEntry(featured) }, { removal = featured }, featured = true)
                    }
                }
            }
            item {
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    ActionTile("Open file", "EPUB or PDF", Icons.Rounded.FolderOpen,
                        palette.accent, onOpenFilePicker, Modifier.weight(1f), primary = true)
                    ActionTile("Quick read", "Paste text", Icons.AutoMirrored.Rounded.Notes,
                        palette.accent, onOpenQuickRead, Modifier.weight(1f))
                }
            }
            item {
                val warning = !serverConfigured || !serverState.vpnActive
                Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp))
                    .background(if (warning) palette.badgeWarnBg else palette.badgeOkBg)
                    .clickable(onClick = onOpenServerSettings).heightIn(min = 48.dp).padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    val ink = if (warning) palette.badgeWarnFg else palette.badgeOkFg
                    Box(Modifier.size(8.dp).background(ink, CircleShape))
                    Text(when {
                        !serverConfigured -> "Set up Tailscale for narration"
                        !serverState.vpnActive -> "Check your Tailscale connection"
                        else -> preferences.speechModel.repo.ifBlank { "Speech server configured" }
                    }, Modifier.weight(1f), color = ink, fontSize = 13.sp)
                    Text("Edit", color = ink, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                }
            }
            if (!bannerMessage.isNullOrBlank()) item {
                Text(bannerMessage, Modifier.fillMaxWidth().background(palette.badgeWarnBg,
                    RoundedCornerShape(12.dp)).clickable(onClick = onDismissBanner).padding(14.dp),
                    color = palette.badgeWarnFg)
            }
            if (recentEntries.size > 1) {
                item { Text("Recently opened", fontSize = 21.sp, color = palette.text,
                    fontFamily = FontFamily.Serif) }
                items(recentEntries.drop(1), key = { it.uriString }) { entry ->
                    LibraryItemCard(entry, coverFileProvider(entry), { onOpenEntry(entry) }, { removal = entry })
                }
            }
        }
        if (isLoadingDocument) {
            androidx.compose.ui.window.Dialog(onDismissRequest = {}) {
                Row(Modifier.background(palette.surface, RoundedCornerShape(20.dp)).padding(24.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    CircularProgressIndicator(Modifier.size(24.dp))
                    Text("Opening document…", color = palette.text)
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
    modifier: Modifier = Modifier,
    primary: Boolean = false
) {
    val palette = LocalReaderPalette.current
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(16.dp))
            .background(if (primary) palette.accent else palette.surfaceAlt)
            .clickable(onClick = onClick)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = if (primary) palette.accentFg else accentTint,
            modifier = Modifier.size(24.dp)
        )
        Column {
            Text(title, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = if (primary) palette.accentFg else palette.text)
            Text(subtitle, fontSize = 12.sp, color = if (primary) palette.accentFg else palette.textMuted)
        }
    }
}

@Composable
private fun LibraryItemCard(
    entry: LibraryEntry,
    coverFile: File?,
    onClick: () -> Unit,
    onDelete: () -> Unit,
    featured: Boolean = false
) {
    val palette = LocalReaderPalette.current
    val coverBitmap = key(coverFile) {
        produceState<ImageBitmap?>(null) {
            val path = coverFile?.absolutePath ?: return@produceState
            value = withContext(Dispatchers.IO) {
                val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(path, options)
                options.inJustDecodeBounds = false
                while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize > 640) {
                    options.inSampleSize *= 2
                }
                BitmapFactory.decodeFile(path, options)?.asImageBitmap()
            }
        }.value
    }

    val progress = if (entry.totalSections > 0) {
        ((entry.lastSectionIndex + 1).toFloat() / entry.totalSections.toFloat()).coerceIn(0f, 1f)
    } else 0f

    Row(
        modifier = if (featured) Modifier.fillMaxWidth() else Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(palette.surface)
            .clickable(onClick = onClick)
            .padding(12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // Cover thumbnail or format icon
        Box(
            modifier = Modifier
                .size(width = if (featured) 68.dp else 50.dp, height = if (featured) 100.dp else 72.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(palette.surfaceAlt),
            contentAlignment = Alignment.Center
        ) {
            if (coverBitmap != null) {
                Image(
                    bitmap = coverBitmap,
                    contentDescription = null,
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
                fontSize = if (featured) 20.sp else 16.sp,
                fontFamily = if (featured) FontFamily.Serif else FontFamily.Default,
                fontWeight = FontWeight.SemiBold,
                color = palette.text,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
            if (entry.author.isNotBlank() && entry.author != "Unknown Author") Text(
                text = entry.author,
                fontSize = 12.sp,
                color = palette.textMuted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            val unit = if (entry.format == DocumentFormat.PDF) "Page" else "Ch."
            Text(
                text = buildString {
                    append(entry.format.name)
                    if (entry.totalSections > 1) append("  ·  $unit ${entry.lastSectionIndex + 1}/${entry.totalSections}")
                    if (entry.bookmarks.isNotEmpty()) append("  ·  ${entry.bookmarks.size} saved")
                },
                fontSize = 12.sp, lineHeight = 17.sp, color = palette.textMuted
            )
            if (entry.totalSections > 1) LinearProgressIndicator(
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
