package com.phonon.reader.data

import com.phonon.reader.model.BlockKind
import com.phonon.reader.model.DocumentFormat
import com.phonon.reader.model.DocumentMetadata
import com.phonon.reader.model.DocumentSection
import com.phonon.reader.model.ParsedDocument
import com.phonon.reader.model.TocEntry
import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.parser.Parser
import java.io.File
import java.net.URI
import java.net.URLDecoder
import java.util.zip.ZipFile

/**
 * Native EPUB 2 & EPUB 3 parser producing structured chapters, metadata, cover art,
 * hierarchical Table of Contents, and sentence-bounded speech chunks.
 */
object EpubParser {

    private data class ManifestItem(
        val id: String,
        val href: String,
        val mediaType: String,
        val properties: String
    )

    fun parse(file: File, uriString: String, fallbackTitle: String): ParsedDocument {
        ZipFile(file).use { zip ->
            val entries = zip.entries().asSequence().associateBy { normalizeZipPath(it.name) }

            fun readBytes(path: String): ByteArray? {
                val normalized = normalizeZipPath(path)
                val entry = entries[normalized]
                    ?: entries[runCatching { URLDecoder.decode(normalized, "UTF-8") }.getOrDefault(normalized)]
                    ?: return null
                return zip.getInputStream(entry).use { it.readBytes() }
            }

            fun readText(path: String): String? = readBytes(path)?.toString(Charsets.UTF_8)

            val opfPath = findOpfPath(::readText, entries.keys)
                ?: throw IllegalArgumentException("Invalid EPUB: could not locate OPF package document.")
            val opfDir = opfPath.substringBeforeLast('/', "")
            val opfXml = readText(opfPath)
                ?: throw IllegalArgumentException("Invalid EPUB: OPF package missing at $opfPath.")
            val opfDoc = Jsoup.parse(opfXml, "", Parser.xmlParser())

            val title = opfDoc.selectFirst("metadata > dc|title, metadata > title")?.text()?.trim()
                ?.takeIf { it.isNotEmpty() } ?: fallbackTitle
            val author = opfDoc.select("metadata > dc|creator, metadata > creator")
                .map { it.text().trim() }.filter { it.isNotEmpty() }.joinToString(", ")
                .ifEmpty { "Unknown Author" }
            val language = opfDoc.selectFirst("metadata > dc|language, metadata > language")
                ?.text()?.trim()?.substringBefore('-')?.lowercase()?.ifEmpty { "en" } ?: "en"
            val publisher = opfDoc.selectFirst("metadata > dc|publisher, metadata > publisher")
                ?.text()?.trim().orEmpty()
            val description = opfDoc.selectFirst("metadata > dc|description, metadata > description")
                ?.text()?.trim().orEmpty()

            val manifest = linkedMapOf<String, ManifestItem>()
            for (item in opfDoc.select("manifest > item")) {
                val id = item.attr("id").trim()
                val href = item.attr("href").trim()
                if (id.isNotEmpty() && href.isNotEmpty()) {
                    manifest[id] = ManifestItem(
                        id = id,
                        href = resolveRelative(opfDir, href),
                        mediaType = item.attr("media-type").trim(),
                        properties = item.attr("properties").trim()
                    )
                }
            }

            // Cover image lookup (EPUB3 properties="cover-image" or EPUB2 meta name="cover")
            val coverIdFromMeta = opfDoc.selectFirst("metadata > meta[name=cover]")?.attr("content")?.trim()
            val coverItem = manifest.values.firstOrNull { "cover-image" in it.properties.split(' ') }
                ?: coverIdFromMeta?.let { manifest[it] }
                ?: manifest.values.firstOrNull {
                    it.mediaType.startsWith("image/") &&
                        (it.id.contains("cover", ignoreCase = true) || it.href.contains("cover", ignoreCase = true))
                }
            val coverBytes = coverItem?.let { readBytes(it.href) }

            val spineIds = opfDoc.select("spine > itemref")
                .filter { it.attr("linear").lowercase() != "no" }
                .map { it.attr("idref").trim() }
                .filter { it.isNotEmpty() }

            val hrefToSectionIndex = mutableMapOf<String, Int>()
            val sections = mutableListOf<DocumentSection>()

            for (idref in spineIds) {
                val item = manifest[idref] ?: continue
                if (!isXhtmlLike(item.mediaType, item.href)) continue
                val html = readText(item.href) ?: continue
                val (sectionTitle, blocks) = extractBlocksFromHtml(html)
                val (paragraphs, chunks) = TextChunker.buildParagraphsAndChunks(blocks)
                if (paragraphs.isEmpty() || chunks.isEmpty()) continue

                val sectionIndex = sections.size
                val resolvedTitle = sectionTitle.ifBlank { "Chapter ${sectionIndex + 1}" }
                sections.add(
                    DocumentSection(
                        index = sectionIndex,
                        title = resolvedTitle,
                        paragraphs = paragraphs,
                        chunks = chunks
                    )
                )
                hrefToSectionIndex[normalizeZipPath(item.href)] = sectionIndex
            }

            if (sections.isEmpty()) {
                throw IllegalArgumentException("No readable text chapters were found in this EPUB.")
            }

            // Extract TOC (EPUB3 Nav first, then EPUB2 NCX)
            val navItem = manifest.values.firstOrNull { "nav" in it.properties.split(' ') }
            val ncxId = opfDoc.selectFirst("spine")?.attr("toc")?.trim()
            val ncxItem = ncxId?.let { manifest[it] }
                ?: manifest.values.firstOrNull { it.mediaType.contains("dtbncx") }

            val tocEntries = mutableListOf<TocEntry>()
            if (navItem != null) {
                readText(navItem.href)?.let { navHtml ->
                    val navDir = navItem.href.substringBeforeLast('/', "")
                    tocEntries.addAll(parseEpub3Nav(navHtml, navDir, hrefToSectionIndex))
                }
            }
            if (tocEntries.isEmpty() && ncxItem != null) {
                readText(ncxItem.href)?.let { ncxXml ->
                    val ncxDir = ncxItem.href.substringBeforeLast('/', "")
                    tocEntries.addAll(parseNcxToc(ncxXml, ncxDir, hrefToSectionIndex))
                }
            }

            // Apply TOC titles back to sections that had generic titles
            val titleBySection = mutableMapOf<Int, String>()
            fun collectTitles(entries: List<TocEntry>) {
                for (entry in entries) {
                    if (entry.sectionIndex !in titleBySection && entry.title.isNotBlank()) {
                        titleBySection[entry.sectionIndex] = entry.title
                    }
                    collectTitles(entry.children)
                }
            }
            collectTitles(tocEntries)

            val namedSections = sections.map { section ->
                val tocTitle = titleBySection[section.index]
                if (!tocTitle.isNullOrBlank() && section.title.startsWith("Chapter ")) {
                    section.copy(title = tocTitle)
                } else {
                    section
                }
            }

            val finalToc = if (tocEntries.isNotEmpty()) {
                tocEntries
            } else {
                namedSections.map { TocEntry(title = it.title, sectionIndex = it.index, level = 0) }
            }

            return ParsedDocument(
                metadata = DocumentMetadata(
                    uriString = uriString,
                    title = title,
                    format = DocumentFormat.EPUB,
                    author = author,
                    language = language,
                    chapterCount = namedSections.size,
                    coverImageBytes = coverBytes,
                    publisher = publisher,
                    description = description
                ),
                sections = namedSections,
                toc = finalToc
            )
        }
    }

    private fun findOpfPath(readText: (String) -> String?, entryPaths: Set<String>): String? {
        val containerXml = readText("META-INF/container.xml")
        if (containerXml != null) {
            val doc = Jsoup.parse(containerXml, "", Parser.xmlParser())
            val fullPath = doc.selectFirst("rootfile")?.attr("full-path")?.trim()
            if (!fullPath.isNullOrEmpty()) return normalizeZipPath(fullPath)
        }
        return entryPaths.firstOrNull { it.endsWith(".opf", ignoreCase = true) }
    }

    private fun isXhtmlLike(mediaType: String, href: String): Boolean {
        val lower = mediaType.lowercase()
        if (lower.contains("html") || lower.contains("xml")) return true
        val ext = href.substringAfterLast('.', "").lowercase()
        return ext in setOf("xhtml", "html", "htm", "xml")
    }

    private fun extractBlocksFromHtml(html: String): Pair<String, List<Triple<BlockKind, Int, String>>> {
        val doc = Jsoup.parse(html)
        doc.select("script, style, noscript, nav[epub|type=toc], svg").remove()

        var title = doc.selectFirst("h1, h2, title")?.text()?.trim().orEmpty()
        val body = doc.body() ?: return title to emptyList()
        val blocks = mutableListOf<Triple<BlockKind, Int, String>>()

        fun walk(element: Element) {
            val tag = element.tagName().lowercase()
            when (tag) {
                "h1", "h2", "h3", "h4", "h5", "h6" -> {
                    val text = element.text().trim()
                    if (text.isNotEmpty()) {
                        val level = tag.substring(1).toIntOrNull() ?: 1
                        if (title.isBlank()) title = text
                        blocks.add(Triple(BlockKind.HEADING, level, text))
                    }
                    return
                }
                "p" -> {
                    val text = element.text().trim()
                    if (text.isNotEmpty()) {
                        blocks.add(Triple(BlockKind.PARAGRAPH, 0, text))
                    }
                    return
                }
                "blockquote" -> {
                    val nestedBlocks = element.select("p, li, h1, h2, h3, h4, h5, h6")
                    if (nestedBlocks.isNotEmpty()) {
                        for (child in nestedBlocks) {
                            val text = child.text().trim()
                            if (text.isNotEmpty()) blocks.add(Triple(BlockKind.QUOTE, 0, text))
                        }
                    } else {
                        val text = element.text().trim()
                        if (text.isNotEmpty()) blocks.add(Triple(BlockKind.QUOTE, 0, text))
                    }
                    return
                }
                "li" -> {
                    val text = element.text().trim()
                    if (text.isNotEmpty()) {
                        blocks.add(Triple(BlockKind.LIST_ITEM, 0, text))
                    }
                    return
                }
                "figcaption" -> {
                    val text = element.text().trim()
                    if (text.isNotEmpty()) {
                        blocks.add(Triple(BlockKind.CAPTION, 0, text))
                    }
                    return
                }
                "div", "section", "article", "main", "aside", "header", "footer", "dd", "dt" -> {
                    val hasBlockChildren = element.children().any { child ->
                        child.tagName().lowercase() in BLOCK_TAGS
                    }
                    if (!hasBlockChildren) {
                        val text = element.text().trim()
                        if (text.isNotEmpty()) {
                            blocks.add(Triple(BlockKind.PARAGRAPH, 0, text))
                        }
                        return
                    }
                }
            }
            for (child in element.children()) {
                walk(child)
            }
        }

        walk(body)

        if (blocks.isEmpty()) {
            val fallback = body.text().trim()
            if (fallback.isNotEmpty()) {
                blocks.add(Triple(BlockKind.PARAGRAPH, 0, fallback))
            }
        }
        return title to blocks
    }

    private fun parseEpub3Nav(
        navHtml: String,
        navDir: String,
        hrefToSectionIndex: Map<String, Int>
    ): List<TocEntry> {
        val doc = Jsoup.parse(navHtml)
        val nav = doc.select("nav").firstOrNull { el ->
            el.attr("epub:type").contains("toc", ignoreCase = true) ||
                el.attr("role").equals("doc-toc", ignoreCase = true)
        } ?: doc.selectFirst("nav") ?: return emptyList()

        val rootList = nav.selectFirst("ol, ul") ?: return emptyList()

        fun parseList(listEl: Element, level: Int): List<TocEntry> {
            val result = mutableListOf<TocEntry>()
            for (li in listEl.children().filter { it.tagName().equals("li", ignoreCase = true) }) {
                val anchor = li.selectFirst("> a, > span > a")
                val label = anchor?.text()?.trim() ?: li.ownText().trim()
                val href = anchor?.attr("href")?.substringBefore('#')?.trim().orEmpty()
                val resolved = if (href.isNotEmpty()) resolveRelative(navDir, href) else ""
                val sectionIdx = hrefToSectionIndex[resolved]
                    ?: hrefToSectionIndex[runCatching { URLDecoder.decode(resolved, "UTF-8") }.getOrDefault(resolved)]

                val childList = li.children().firstOrNull { it.tagName().lowercase() in setOf("ol", "ul") }
                val children = childList?.let { parseList(it, level + 1) }.orEmpty()

                if (label.isNotEmpty() && (sectionIdx != null || children.isNotEmpty())) {
                    result.add(
                        TocEntry(
                            title = label,
                            sectionIndex = sectionIdx ?: children.first().sectionIndex,
                            level = level,
                            children = children
                        )
                    )
                }
            }
            return result
        }

        return parseList(rootList, 0)
    }

    private fun parseNcxToc(
        ncxXml: String,
        ncxDir: String,
        hrefToSectionIndex: Map<String, Int>
    ): List<TocEntry> {
        val doc = Jsoup.parse(ncxXml, "", Parser.xmlParser())
        val navMap = doc.selectFirst("navMap") ?: return emptyList()

        fun parseNavPoints(parent: Element, level: Int): List<TocEntry> {
            val result = mutableListOf<TocEntry>()
            for (np in parent.children().filter { it.tagName().equals("navPoint", ignoreCase = true) }) {
                val label = np.selectFirst("> navLabel > text")?.text()?.trim().orEmpty()
                val src = np.selectFirst("> content")?.attr("src")?.substringBefore('#')?.trim().orEmpty()
                val resolved = if (src.isNotEmpty()) resolveRelative(ncxDir, src) else ""
                val sectionIdx = hrefToSectionIndex[resolved]
                    ?: hrefToSectionIndex[runCatching { URLDecoder.decode(resolved, "UTF-8") }.getOrDefault(resolved)]
                val children = parseNavPoints(np, level + 1)

                if (label.isNotEmpty() && (sectionIdx != null || children.isNotEmpty())) {
                    result.add(
                        TocEntry(
                            title = label,
                            sectionIndex = sectionIdx ?: children.first().sectionIndex,
                            level = level,
                            children = children
                        )
                    )
                }
            }
            return result
        }

        return parseNavPoints(navMap, 0)
    }

    private fun resolveRelative(baseDir: String, href: String): String {
        val cleanHref = href.substringBefore('#').substringBefore('?')
        val combined = if (baseDir.isEmpty()) cleanHref else "$baseDir/$cleanHref"
        return normalizeZipPath(
            runCatching { URI("/$combined").normalize().path }.getOrDefault(combined)
        )
    }

    private fun normalizeZipPath(path: String): String =
        path.replace('\\', '/').trimStart('/')

    private val BLOCK_TAGS = setOf(
        "h1", "h2", "h3", "h4", "h5", "h6", "p", "blockquote", "div", "section",
        "article", "main", "ul", "ol", "li", "table", "figure", "figcaption", "pre", "dl"
    )
}
