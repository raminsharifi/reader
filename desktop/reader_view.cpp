#include "reader_view.h"

#include <QAbstractTextDocumentLayout>
#include <QApplication>
#include <QContextMenuEvent>
#include <QJsonArray>
#include <QMenu>
#include <QMouseEvent>
#include <QScrollBar>
#include <algorithm>

ReaderView::ReaderView(QWidget *parent) : QTextEdit(parent)
{
    setObjectName("ReaderTextView");
    setReadOnly(true);
    setAcceptRichText(false);
    setViewportMargins(36, 24, 36, 24);
    document()->setDocumentMargin(8);
}

void ReaderView::setSection(const QJsonObject &section, const Theme &theme, int fontSize)
{
    theme_ = &theme;
    ranges_.clear();
    clickOrigin_.reset();
    setExtraSelections({});
    clear();

    auto palette = this->palette();
    palette.setColor(QPalette::Base, theme.color("reader_bg"));
    palette.setColor(QPalette::Text, theme.color("reader_fg"));
    palette.setColor(QPalette::Highlight, theme.color("accent"));
    palette.setColor(QPalette::HighlightedText, theme.color("accent_fg"));
    setPalette(palette);
    viewport()->setPalette(palette);

    QFont font("Charter", fontSize);
    font.setStyleHint(QFont::Serif);
    document()->setDefaultFont(font);
    QTextCursor cursor(document());
    const auto chunks = section.value("chunks").toArray();
    const auto paragraphs = section.value("paragraphs").toArray();
    if (paragraphs.isEmpty()) {
        const bool needsOcr = section.value("needs_ocr").toBool();
        QTextCharFormat muted;
        muted.setForeground(theme.color("text_muted"));
        cursor.insertText(needsOcr ? tr("Use offline OCR to read text from this scan or figure.")
                                   : tr("No readable text in this section."), muted);
        return;
    }

    cursor.beginEditBlock();
    for (const auto &item : paragraphs) {
        const auto paragraph = item.toObject();
        const auto kind = paragraph.value("kind").toString();
        QTextBlockFormat block;
        QTextCharFormat characters;
        QFont paragraphFont(font);
        characters.setForeground(theme.color("reader_fg"));
        block.setLineHeight(145, QTextBlockFormat::ProportionalHeight);
        block.setBottomMargin(fontSize * 0.85);
        if (kind == "heading") {
            const int level = std::clamp(paragraph.value("heading_level").toInt(2), 1, 6);
            constexpr double scale[] = {1.62, 1.38, 1.22, 1.12, 1.05, 1.0};
            paragraphFont.setPointSizeF(fontSize * scale[level - 1]);
            paragraphFont.setBold(true);
            block.setTopMargin(fontSize * 0.5);
            block.setLineHeight(128, QTextBlockFormat::ProportionalHeight);
        } else if (kind == "quote") {
            paragraphFont.setItalic(true);
            block.setLeftMargin(18);
            block.setBackground(theme.color("surface_alt"));
        } else if (kind == "list_item") {
            block.setLeftMargin(17);
        } else if (kind == "caption") {
            paragraphFont.setItalic(true);
            characters.setForeground(theme.color("text_muted"));
        }
        characters.setFont(paragraphFont);
        if (cursor.position() == 0) {
            cursor.setBlockFormat(block);
            cursor.setCharFormat(characters);
        } else {
            cursor.insertBlock(block, characters);
        }

        const auto indices = paragraph.value("chunk_indices").toArray();
        if (indices.isEmpty()) {
            cursor.insertText(paragraph.value("text").toString(), characters);
            continue;
        }
        if (kind == "quote" || kind == "list_item") {
            QTextCharFormat symbol(characters);
            symbol.setForeground(theme.color("accent"));
            cursor.insertText(kind == "quote" ? QStringLiteral("▎ ") : QStringLiteral("•  "), symbol);
        }
        bool first = true;
        for (const auto &index : indices) {
            if (!first)
                cursor.insertText(" ", characters);
            first = false;
            const int chunk = index.toInt();
            const int start = cursor.position();
            cursor.insertText(chunks.at(chunk).toObject().value("text").toString(), characters);
            ranges_.append({start, cursor.position(), chunk});
        }
    }
    cursor.endEditBlock();
    cursor.movePosition(QTextCursor::Start);
    setTextCursor(cursor);
    verticalScrollBar()->setValue(0);
}

QString ReaderView::selectionText() const
{
    auto text = textCursor().selectedText();
    return text.replace(QChar(0x2029), '\n').replace(QChar(0x2028), '\n').trimmed();
}

int ReaderView::chunkAt(const QPointF &viewportPos) const
{
    const QPointF offset(horizontalScrollBar()->value(), verticalScrollBar()->value());
    const int position = document()->documentLayout()->hitTest(viewportPos + offset, Qt::ExactHit);
    const auto found = std::upper_bound(ranges_.begin(), ranges_.end(), position,
                                      [](int pos, const Range &range) { return pos < range.start; });
    if (found == ranges_.begin())
        return -1;
    const auto &range = *std::prev(found);
    return position <= range.end ? range.chunk : -1;
}

void ReaderView::highlight(int chunk, bool scroll)
{
    // Chunk indices normally match display order. Keep the fallback for
    // sections with skipped or reordered blocks.
    const auto direct = chunk >= 0 && chunk < ranges_.size() && ranges_.at(chunk).chunk == chunk;
    const auto found = direct ? ranges_.cbegin() + chunk : std::find_if(
        ranges_.cbegin(), ranges_.cend(), [chunk](const Range &range) { return range.chunk == chunk; });
    if (found != ranges_.cend()) {
        const auto &range = *found;
        QTextEdit::ExtraSelection selection;
        selection.cursor = QTextCursor(document());
        selection.cursor.setPosition(range.start);
        const auto top = cursorRect(selection.cursor);
        selection.cursor.setPosition(range.end, QTextCursor::KeepAnchor);
        selection.format.setBackground(theme_->color("highlight_bg"));
        selection.format.setForeground(theme_->color("highlight_fg"));
        selection.format.setUnderlineStyle(QTextCharFormat::SingleUnderline);
        selection.format.setUnderlineColor(theme_->color("playback_accent"));
        setExtraSelections({selection});
        if (scroll) {
            const auto bottom = cursorRect(selection.cursor);
            const int height = viewport()->height();
            if (top.top() < height / 5 || bottom.bottom() > height * 4 / 5) {
                auto *bar = verticalScrollBar();
                bar->setValue(bar->value() + (top.top() + bottom.bottom() - height) / 2);
            }
        }
        return;
    }
    setExtraSelections({});
}

void ReaderView::mousePressEvent(QMouseEvent *event)
{
    clickOrigin_.reset();
    if (event->button() == Qt::LeftButton && !event->modifiers())
        clickOrigin_ = event->position();
    QTextEdit::mousePressEvent(event);
}

void ReaderView::mouseMoveEvent(QMouseEvent *event)
{
    if (clickOrigin_ && (event->position() - *clickOrigin_).manhattanLength() >= QApplication::startDragDistance())
        clickOrigin_.reset();
    QTextEdit::mouseMoveEvent(event);
}

void ReaderView::mouseReleaseEvent(QMouseEvent *event)
{
    const bool click = event->button() == Qt::LeftButton && clickOrigin_.has_value();
    clickOrigin_.reset();
    QTextEdit::mouseReleaseEvent(event);
    if (click && !textCursor().hasSelection()) {
        const int chunk = chunkAt(event->position());
        if (chunk >= 0)
            emit readFrom(chunk);
    }
}

void ReaderView::contextMenuEvent(QContextMenuEvent *event)
{
    QMenu menu(this);
    const int chunk = chunkAt(event->pos());
    auto *read = menu.addAction(tr("Read from Here"));
    read->setEnabled(chunk >= 0);
    auto *selection = menu.addAction(tr("Read Selected Text"));
    selection->setEnabled(!selectionText().isEmpty());
    auto *save = menu.addAction(tr("Bookmark This Passage"));
    save->setEnabled(chunk >= 0);
    menu.addSeparator();
    auto *copyText = menu.addAction(tr("Copy"), this, &QTextEdit::copy);
    copyText->setEnabled(textCursor().hasSelection());
    menu.addAction(tr("Select All"), this, &QTextEdit::selectAll);
    const auto *choice = menu.exec(event->globalPos());
    if (choice == read)
        emit readFrom(chunk);
    else if (choice == selection)
        emit readSelection(selectionText());
    else if (choice == save)
        emit bookmark(chunk);
}
