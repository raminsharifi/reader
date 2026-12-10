package com.phonon.reader.data

import android.graphics.Bitmap
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.phonon.reader.model.BlockKind
import com.phonon.reader.model.DocumentSection
import kotlinx.coroutines.tasks.await

/**
 * 100% on-device offline OCR for scanned PDF pages using Google ML Kit Text Recognition.
 * Runs locally on the Galaxy S26 Ultra without sending document pages over the network.
 */
object OnDeviceOcr {

    suspend fun recognizePdfSection(bitmap: Bitmap, section: DocumentSection): DocumentSection {
        val recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        try {
            val image = InputImage.fromBitmap(bitmap, 0)
            val visionText = recognizer.process(image).await()
            val rawBlocks = visionText.textBlocks
                .map { it.text.replace("\r\n", "\n").replace("\n", " ").trim() }
                .filter { it.isNotEmpty() }
                .map { Triple(BlockKind.OCR, 0, it) }

            if (rawBlocks.isEmpty()) {
                return section.copy(ocrApplied = true)
            }

            val (paragraphs, chunks) = TextChunker.buildParagraphsAndChunks(rawBlocks, isOcr = true)
            return section.copy(
                paragraphs = paragraphs,
                chunks = chunks,
                needsOcr = false,
                ocrApplied = true
            )
        } finally {
            recognizer.close()
        }
    }
}
