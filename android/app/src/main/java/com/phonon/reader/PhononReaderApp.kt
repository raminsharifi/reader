package com.phonon.reader

import android.app.Application
import com.phonon.reader.data.DocumentLoader
import com.phonon.reader.data.LibraryRepository
import com.phonon.reader.data.TailscaleSpeechClient
import com.phonon.reader.playback.AudioPrefetcher
import com.phonon.reader.playback.PlaybackController
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader

class PhononReaderApp : Application() {

    lateinit var libraryRepository: LibraryRepository
        private set
    lateinit var documentLoader: DocumentLoader
        private set
    lateinit var speechClient: TailscaleSpeechClient
        private set
    lateinit var audioPrefetcher: AudioPrefetcher
        private set
    lateinit var playbackController: PlaybackController
        private set

    override fun onCreate() {
        super.onCreate()
        PDFBoxResourceLoader.init(applicationContext)

        libraryRepository = LibraryRepository(applicationContext)
        documentLoader = DocumentLoader(applicationContext)
        speechClient = TailscaleSpeechClient.fromContext(applicationContext)
        audioPrefetcher = AudioPrefetcher(applicationContext, speechClient)
        playbackController = PlaybackController(applicationContext, libraryRepository, audioPrefetcher)
    }
}
