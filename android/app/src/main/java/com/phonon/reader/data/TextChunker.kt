package com.phonon.reader.data

import com.phonon.reader.model.BlockKind
import com.phonon.reader.model.ParagraphBlock
import com.phonon.reader.model.SpeechChunk

/**
 * Kotlin port of `backend/app/text_chunker.py` & `models.build_paragraphs_and_chunks`.
 * Cleans markdown/HTML/URLs and splits paragraphs into natural sentence-bounded TTS chunks.
 */
object TextChunker {
    const val DEFAULT_MAX_CHARS = 280

    private val ABBREVIATIONS = listOf(
        "Mr", "Mrs", "Ms", "Dr", "Prof", "Sr", "Jr", "St",
        "vs", "etc", "e.g", "i.e", "Fig", "No", "Inc", "Ltd", "Corp", "U.S", "U.K"
    )

    private const val DOT_PLACEHOLDER = "\u2024"

    private val CODE_FENCE_RE = Regex("```[\\s\\S]*?```")
    private val INLINE_CODE_RE = Regex("`([^`]+)`")
    private val MD_IMAGE_RE = Regex("!\\[([^\\]]*)\\]\\(([^)\\s]+)(?:\\s+\"[^\"]*\")?\\)")
    private val MD_LINK_RE = Regex("\\[([^\\]]+)\\]\\(([^)]+)\\)")
    private val RAW_URL_RE = Regex("(?:https?://|www\\.)\\S+", RegexOption.IGNORE_CASE)
    private val HTML_TAG_RE = Regex("<[^>]+>")
    private val MD_HEADING_RE = Regex("^\\s*#{1,6}\\s+", RegexOption.MULTILINE)
    private val MD_BLOCKQUOTE_RE = Regex("^\\s*>\\s?", RegexOption.MULTILINE)
    private val MD_LIST_BULLET_RE = Regex("^\\s*(?:[-*+•]|(?:\\d+[.)]))\\s+", RegexOption.MULTILINE)
    private val MD_TABLE_SEP_RE = Regex("^\\s*\\|?(?:\\s*:?-{3,}:?\\s*\\|)+\\s*$", RegexOption.MULTILINE)
    private val MD_HR_RE = Regex("^\\s*(?:[-*_]\\s*){3,}$", RegexOption.MULTILINE)
    private val MD_EMPHASIS_RE = Regex("(\\*\\*|__|\\*|_|~~)(.+?)\\1")
    private val ESCAPE_RE = Regex("\\\\([\\\\`*_{}\\[\\]()#+\\-.!])")
    private val MULTI_SPACE_RE = Regex("[ \\t]+")
    private val MULTI_NEWLINE_RE = Regex("\\n{3,}")
    private val SPACE_BEFORE_PUNCT_RE = Regex("\\s+([,.;:!?])")
    private val EMPTY_PARENS_RE = Regex("\\(\\s*\\)|\\[\\s*\\]")

    private val ABBREV_PATTERN = Regex(
        "\\b(${ABBREVIATIONS.joinToString("|") { Regex.escape(it) }})\\.",
        RegexOption.IGNORE_CASE
    )
    private val DECIMAL_PATTERN = Regex("(\\d)\\.(\\d)")
    private val SENTENCE_SPLIT_RE = Regex("(?<=[.!?…])\\s+")
    private val CLAUSE_SPLIT_RE = Regex("(?<=[,;:—–-])\\s+")

    private val GENERIC_ALT_VALUES = setOf(
        "image", "img", "photo", "picture", "pic", "icon", "logo",
        "thumbnail", "avatar", "banner", "graphic", "screenshot", "placeholder", "untitled"
    )
    private val GENERIC_ALT_FILE_RE = Regex("(?:img|dsc|pxl|screenshot|image)[ _-]?\\d+")
    private val NON_ALNUM_RE = Regex("[^a-z0-9]+")

    fun cleanTextForSpeech(text: String, includeImageAlts: Boolean = false): String {
        if (text.isBlank()) return ""

        var cleaned = decodeBasicEntities(text)
            .replace("\r\n", "\n")
            .replace("\r", "\n")

        cleaned = CODE_FENCE_RE.replace(cleaned, "\n")

        cleaned = MD_IMAGE_RE.replace(cleaned) { match ->
            val alt = match.groupValues[1].trim()
            if (includeImageAlts && alt.isNotEmpty() && !isGenericAlt(alt)) {
                val terminated = if (alt.last() in ".!?") alt else "$alt."
                " Image: $terminated "
            } else {
                " "
            }
        }

        cleaned = MD_LINK_RE.replace(cleaned) { match ->
            val label = match.groupValues[1].trim()
            if (RAW_URL_RE.matches(label)) "" else label
        }

        cleaned = HTML_TAG_RE.replace(cleaned, " ")
        cleaned = RAW_URL_RE.replace(cleaned, "")
        cleaned = MD_TABLE_SEP_RE.replace(cleaned, "")
        cleaned = MD_HR_RE.replace(cleaned, "\n")
        cleaned = MD_HEADING_RE.replace(cleaned, "")
        cleaned = MD_BLOCKQUOTE_RE.replace(cleaned, "")
        cleaned = MD_LIST_BULLET_RE.replace(cleaned, "")
        cleaned = INLINE_CODE_RE.replace(cleaned, "$1")

        repeat(3) {
            val updated = MD_EMPHASIS_RE.replace(cleaned, "$2")
            if (updated == cleaned) return@repeat
            cleaned = updated
        }

        cleaned = cleaned.replace("|", ", ")
        cleaned = ESCAPE_RE.replace(cleaned, "$1")
        cleaned = MULTI_NEWLINE_RE.replace(cleaned, "\n\n")

        val paragraphs = mutableListOf<String>()
        for (rawPara in cleaned.split("\n\n")) {
            val lines = rawPara.split("\n")
                .map { MULTI_SPACE_RE.replace(it, " ").trim() }
                .filter { it.isNotEmpty() }
            if (lines.isEmpty()) continue
            var merged = lines.joinToString(" ")
            merged = SPACE_BEFORE_PUNCT_RE.replace(merged, "$1")
            merged = EMPTY_PARENS_RE.replace(merged, "")
            merged = MULTI_SPACE_RE.replace(merged, " ").trim()
            if (merged.isNotEmpty()) {
                paragraphs.add(merged)
            }
        }
        return paragraphs.joinToString("\n\n")
    }

    fun chunkTextForSpeech(
        text: String,
        maxChars: Int = DEFAULT_MAX_CHARS,
        includeImageAlts: Boolean = false,
        packSentences: Boolean = false
    ): List<String> {
        val effectiveMax = maxChars.coerceAtLeast(40)
        val cleaned = cleanTextForSpeech(text, includeImageAlts = includeImageAlts)
        if (cleaned.isBlank()) return emptyList()

        val paragraphs = cleaned.split("\n\n").filter { it.isNotBlank() }
        val result = mutableListOf<String>()

        for (paragraph in paragraphs) {
            val sentences = splitSentences(paragraph)
            if (!packSentences) {
                for (sentence in sentences) {
                    result.addAll(splitOversizedSentence(sentence, effectiveMax))
                }
                continue
            }
            var current = ""
            for (sentence in sentences) {
                for (piece in splitOversizedSentence(sentence, effectiveMax)) {
                    if (current.isEmpty()) {
                        current = piece
                    } else if (current.length + 1 + piece.length <= effectiveMax) {
                        current = "$current $piece"
                    } else {
                        result.add(current)
                        current = piece
                    }
                }
            }
            if (current.isNotEmpty()) result.add(current)
        }
        return result
    }

    fun buildParagraphsAndChunks(
        rawBlocks: List<Triple<BlockKind, Int, String>>,
        maxChars: Int = DEFAULT_MAX_CHARS,
        isOcr: Boolean = false
    ): Pair<List<ParagraphBlock>, List<SpeechChunk>> {
        val paragraphs = mutableListOf<ParagraphBlock>()
        val chunks = mutableListOf<SpeechChunk>()

        for ((kind, headingLevel, rawText) in rawBlocks) {
            if (rawText.isBlank()) continue
            val displayText = rawText.split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ").trim()
            if (displayText.isEmpty()) continue

            var chunkTexts = chunkTextForSpeech(
                displayText,
                maxChars = maxChars,
                includeImageAlts = false,
                packSentences = false
            )
            if (chunkTexts.isEmpty()) {
                val fallback = cleanTextForSpeech(displayText, includeImageAlts = false)
                if (fallback.isBlank()) continue
                chunkTexts = listOf(fallback)
            }

            val paraIdx = paragraphs.size
            val paraChunkIndices = mutableListOf<Int>()
            val isHeading = kind == BlockKind.HEADING

            for (chunkText in chunkTexts) {
                val trimmed = chunkText.trim()
                if (trimmed.isEmpty()) continue
                val chunkIdx = chunks.size
                chunks.add(
                    SpeechChunk(
                        chunkIndex = chunkIdx,
                        text = trimmed,
                        paragraphIndex = paraIdx,
                        isHeading = isHeading,
                        isOcr = isOcr || kind == BlockKind.OCR
                    )
                )
                paraChunkIndices.add(chunkIdx)
            }

            if (paraChunkIndices.isEmpty()) continue
            paragraphs.add(
                ParagraphBlock(
                    index = paraIdx,
                    text = displayText,
                    kind = kind,
                    headingLevel = if (isHeading) headingLevel else 0,
                    chunkIndices = paraChunkIndices
                )
            )
        }

        return paragraphs to chunks
    }

    private fun isGenericAlt(alt: String): Boolean {
        val normalized = NON_ALNUM_RE.replace(alt.lowercase(), " ").trim()
        if (normalized.length < 3) return true
        if (normalized in GENERIC_ALT_VALUES) return true
        return GENERIC_ALT_FILE_RE.matches(normalized)
    }

    private fun splitSentences(paragraph: String): List<String> {
        var protected = ABBREV_PATTERN.replace(paragraph) { "${it.groupValues[1]}$DOT_PLACEHOLDER" }
        protected = DECIMAL_PATTERN.replace(protected) { "${it.groupValues[1]}$DOT_PLACEHOLDER${it.groupValues[2]}" }
        return SENTENCE_SPLIT_RE.split(protected)
            .map { it.replace(DOT_PLACEHOLDER, ".").trim() }
            .filter { it.isNotEmpty() }
    }

    private fun splitOversizedSentence(sentence: String, maxChars: Int): List<String> {
        if (sentence.length <= maxChars) return listOf(sentence)

        val clauses = CLAUSE_SPLIT_RE.split(sentence).map { it.trim() }.filter { it.isNotEmpty() }
        if (clauses.size > 1) {
            val packed = mutableListOf<String>()
            var current = ""
            for (clause in clauses) {
                if (clause.length > maxChars) {
                    if (current.isNotEmpty()) {
                        packed.add(current)
                        current = ""
                    }
                    packed.addAll(splitByWords(clause, maxChars))
                } else if (current.isEmpty()) {
                    current = clause
                } else if (current.length + 1 + clause.length <= maxChars) {
                    current = "$current $clause"
                } else {
                    packed.add(current)
                    current = clause
                }
            }
            if (current.isNotEmpty()) packed.add(current)
            return packed
        }
        return splitByWords(sentence, maxChars)
    }

    private fun splitByWords(text: String, maxChars: Int): List<String> {
        val words = text.split(Regex("\\s+")).filter { it.isNotEmpty() }
        val segments = mutableListOf<String>()
        var current = ""
        for (word in words) {
            if (word.length > maxChars) {
                if (current.isNotEmpty()) {
                    segments.add(current)
                    current = ""
                }
                var i = 0
                while (i < word.length) {
                    segments.add(word.substring(i, (i + maxChars).coerceAtMost(word.length)))
                    i += maxChars
                }
                continue
            }
            if (current.isEmpty()) {
                current = word
            } else if (current.length + 1 + word.length <= maxChars) {
                current = "$current $word"
            } else {
                segments.add(current)
                current = word
            }
        }
        if (current.isNotEmpty()) segments.add(current)
        return segments
    }

    private fun decodeBasicEntities(input: String): String =
        input
            .replace("&nbsp;", " ")
            .replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", "\"")
            .replace("&#39;", "'")
            .replace("&apos;", "'")
            .replace("&mdash;", "—")
            .replace("&ndash;", "–")
            .replace("&hellip;", "…")
}
