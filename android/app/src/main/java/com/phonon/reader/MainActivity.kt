package com.phonon.reader

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.phonon.reader.ui.ReaderViewModel
import com.phonon.reader.ui.adaptive.ProvideReaderWindowSize
import com.phonon.reader.ui.screens.LocalSentenceDrawObserver
import com.phonon.reader.ui.theme.PhononReaderTheme
import com.phonon.reader.ui.theme.ReaderPalettes

open class MainActivity : ComponentActivity() {

    private val viewModel: ReaderViewModel by viewModels()
    protected open val sentenceDrawObserver: ((Int) -> Unit)? = null

    private val requestNotificationPermission = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { /* optional for MediaSession notification */ }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                requestNotificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
            }
        }

        // The retained ViewModel already owns the document and playback on recreation.
        if (savedInstanceState == null) handleIncomingIntent(intent)

        setContent {
            val preferences by viewModel.preferences.collectAsStateWithLifecycle()
            val uiState by viewModel.uiState.collectAsStateWithLifecycle()

            val palette = ReaderPalettes.forId(preferences.theme)
            LaunchedEffect(palette.isDark) {
                val style = if (palette.isDark) {
                    SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
                } else {
                    SystemBarStyle.light(
                        android.graphics.Color.TRANSPARENT,
                        android.graphics.Color.TRANSPARENT
                    )
                }
                enableEdgeToEdge(statusBarStyle = style, navigationBarStyle = style)
            }

            // Keep screen on during active reading if enabled
            LaunchedEffect(preferences.keepScreenOn, uiState.document != null) {
                if (preferences.keepScreenOn && uiState.document != null) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
            }

            CompositionLocalProvider(LocalSentenceDrawObserver provides sentenceDrawObserver) {
                ProvideReaderWindowSize {
                    PhononReaderTheme(themeId = preferences.theme) {
                        PhononSpatialAppRoot(
                            viewModel = viewModel,
                            onPersistReadPermission = { uri ->
                                runCatching {
                                    contentResolver.takePersistableUriPermission(
                                        uri,
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION
                                    )
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        when (intent.action) {
            Intent.ACTION_VIEW -> {
                intent.data?.let { uri ->
                    viewModel.openDocumentUri(uri)
                }
            }
            Intent.ACTION_SEND -> {
                if (intent.type?.startsWith("text/") == true) {
                    val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT).orEmpty()
                    val sharedTitle = intent.getStringExtra(Intent.EXTRA_SUBJECT).orEmpty()
                    if (sharedText.isNotBlank()) {
                        viewModel.openQuickReadText(sharedTitle, sharedText, autoPlay = false)
                    }
                }
            }
        }
    }
}
