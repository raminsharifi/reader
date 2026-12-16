package com.phonon.reader.visual

import android.content.Context
import android.content.ContextWrapper
import android.content.res.Resources
import com.phonon.reader.R
import java.util.Locale

// Keep deliberately long translations in the screenshot fixtures. Packaging a
// partial language in the app would mix German and English on real devices.
internal class GermanPreviewContext(base: Context) : ContextWrapper(base) {
    private val previewResources = GermanPreviewResources(base.resources)
    override fun getResources(): Resources = previewResources
}

@Suppress("DEPRECATION")
private class GermanPreviewResources(private val source: Resources) :
    Resources(source.assets, source.displayMetrics, source.configuration) {
    override fun getString(id: Int): String = when (id) {
        R.string.library_title -> "Bibliothek"
        R.string.open_book -> "Buchdatei öffnen"
        R.string.paste_text -> "Text einfügen"
        R.string.voice_settings -> "Sprachausgabe einstellen"
        R.string.continue_reading_drag_to_orbit -> "WEITERLESEN · ZUM DREHEN ZIEHEN"
        R.string.resume_reading -> "An der Leseposition fortfahren"
        R.string.spatial_shelf -> "Räumliches Bücherregal"
        R.string.reading_vault -> "Gespeicherte Leseausgaben"
        R.string.chapter -> "Kapitel"
        R.string.reading_position -> "%1\$s\u00a0%2\$d von\u00a0%3\$d"
        R.string.sentence_number -> "Satz\u00a0%1\$d"
        R.string.chapter_position -> "KAPITEL\u00a0%1\$d VON\u00a0%2\$d"
        R.string.scrub_sentence -> "SATZ %1\$d VON %2\$d"
        R.string.toc -> "Inhaltsverzeichnis"
        R.string.bookmarks -> "Gespeicherte Lesezeichen"
        R.string.action_search -> "Ausgabe durchsuchen"
        R.string.theme -> "Farbgestaltung"
        R.string.speed_dial -> "Vorlesegeschwindigkeit"
        R.string.voice -> "Vorlesestimme"
        R.string.wav_export -> "Als WAV-Datei exportieren"
        R.string.narration -> "Einstellungen für die Sprachausgabe"
        R.string.offline_voices_hint -> "Englische Vorlesestimmen sind nach einem einmaligen Download von Hugging Face ohne Internetverbindung verfügbar."
        R.string.profile_studio -> "Lokale Studio-Sprachausgabe"
        R.string.profile_battery -> "Akkuschonende lokale Sprachausgabe"
        R.string.profile_server -> "Sprachausgabe über den Heimserver"
        R.string.narration_selected -> "Ausgewählt"
        R.string.action_use -> "Verwenden"
        R.string.download_use -> "Herunterladen und verwenden"
        R.string.stream_over_tailscale -> "Über die Tailscale-Verbindung streamen"
        R.string.fallback_consent -> "Wenn die lokale Sprachausgabe nicht startet, darf der Text zum Vorlesen und für den WAV-Export an %1\$s gesendet werden."
        R.string.homelab_speech_server -> "Sprachausgabeserver im Heimnetzwerk"
        R.string.homelab_description -> "Streamt die Sprachausgabe von audio.cpp und FastAPI über Tailscale."
        R.string.tailscale_on -> "Tailscale verbunden"
        R.string.tailscale_homelab_url -> "Tailscale-Adresse des Heimservers"
        R.string.list_models -> "Verfügbare Sprachmodelle anzeigen"
        else -> source.getString(id)
    }

    override fun getString(id: Int, vararg formatArgs: Any): String =
        String.format(Locale.GERMAN, getString(id), *formatArgs)

    override fun getQuantityString(id: Int, quantity: Int, vararg formatArgs: Any): String =
        if (id == R.plurals.section_sentences) {
            val unit = if (quantity == 1) "SATZ" else "SÄTZE"
            String.format(Locale.GERMAN, "%s · %d $unit", *formatArgs)
        } else {
            source.getQuantityString(id, quantity, *formatArgs)
        }
}
