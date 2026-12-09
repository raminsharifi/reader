#include "main_window.h"
#include "reader_view.h"
#include "theme.h"

#include <QComboBox>
#include <QFile>
#include <QImage>
#include <QJsonDocument>
#include <QLabel>
#include <QPainter>
#include <QPdfWriter>
#include <QPushButton>
#include <QScrollBar>
#include <QSignalSpy>
#include <QTemporaryDir>
#include <QtTest>

namespace {
QPoint textPoint(ReaderView &reader, const QString &word)
{
    auto cursor = reader.document()->find(word);
    cursor.setPosition(cursor.selectionStart() + 2);
    return reader.cursorRect(cursor).center();
}

void writePdf(const QString &path)
{
    QPdfWriter pdf(path);
    pdf.setResolution(72);
    pdf.setTitle("Native Reader Test");
    QPainter painter(&pdf);
    painter.setFont(QFont("Helvetica Neue", 16));
    painter.drawText(QPoint(48, 104), "First sentence. Second sentence.");
    pdf.newPage();
    painter.drawText(QPoint(48, 104), "A different page.");
}

QJsonObject library(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    return QJsonDocument::fromJson(file.readAll()).object();
}
}

class ReaderTests final : public QObject {
    Q_OBJECT

private slots:
    void clickReadsSentenceAndDragSelects();
    void opensPdfRendersAndPersistsPosition();
    void runsOfflineOcrOnScannedPdf();
};

void ReaderTests::clickReadsSentenceAndDragSelects()
{
    ReaderView reader;
    reader.resize(700, 400);
    const auto first = QJsonObject{{"text", "First sentence."}};
    const auto second = QJsonObject{{"text", "Second sentence."}};
    QJsonArray paragraphs;
    QJsonArray chunks;
    for (int index = 0; index < 30; ++index) {
        const int start = chunks.size();
        paragraphs.append(QJsonObject{{"chunk_indices", QJsonArray{start, start + 1}}});
        chunks.append(first);
        chunks.append(second);
    }
    reader.setSection({{"paragraphs", paragraphs}, {"chunks", chunks}}, Theme::get("dark"), 16);
    reader.show();
    QVERIFY(QTest::qWaitForWindowExposed(&reader));

    QTextCursor cursor(reader.document());
    cursor.movePosition(QTextCursor::End);
    reader.setTextCursor(cursor);
    reader.ensureCursorVisible();
    QVERIFY(reader.verticalScrollBar()->value() > 0);
    cursor.movePosition(QTextCursor::Left, QTextCursor::MoveAnchor, 12);
    const QPoint secondPoint = reader.cursorRect(cursor).center();

    QSignalSpy activation(&reader, &ReaderView::readFrom);
    QTest::mouseClick(reader.viewport(), Qt::LeftButton, {}, secondPoint);
    QCOMPARE(activation.size(), 1);
    QCOMPARE(activation.first().first().toInt(), 59);
    activation.clear();

    cursor.movePosition(QTextCursor::Left, QTextCursor::MoveAnchor, 14);
    const QPoint firstPoint = reader.cursorRect(cursor).center();
    QTest::mousePress(reader.viewport(), Qt::LeftButton, {}, firstPoint);
    QTest::mouseMove(reader.viewport(), secondPoint);
    QTest::mouseRelease(reader.viewport(), Qt::LeftButton, {}, secondPoint);
    QVERIFY(!reader.selectionText().isEmpty());
    QCOMPARE(activation.size(), 0);
}

void ReaderTests::opensPdfRendersAndPersistsPosition()
{
    QTemporaryDir directory;
    QVERIFY(directory.isValid());
    const QString libraryPath = directory.filePath("library.json");
    qputenv("PHONON_LIBRARY_PATH", libraryPath.toUtf8());
    const QByteArray preferences = R"({"preferences":{"volume":0,"auto_advance_sections":false}})";
    QFile initial(libraryPath);
    QVERIFY(initial.open(QIODevice::WriteOnly));
    QCOMPARE(initial.write(preferences), preferences.size());
    initial.close();
    const QString document = directory.filePath("Native Reader Test.pdf");
    writePdf(document);
    {
        MainWindow window(document);
        window.show();
        auto *reader = window.findChild<ReaderView *>();
        auto *preview = window.findChild<QLabel *>("PdfPageImage");
        auto *theme = window.findChild<QComboBox *>("ThemeSelector");
        auto *offline = window.findChild<QLabel *>("OfflineStatus");
        auto *status = window.findChild<QLabel *>("ReaderStatus");
        QVERIFY(reader && preview && theme && offline && status);
        QTRY_VERIFY_WITH_TIMEOUT(reader->toPlainText().contains("Second sentence."), 5000);
        QTRY_VERIFY_WITH_TIMEOUT(!preview->pixmap().isNull(), 5000);
        QCOMPARE(theme->currentText(), QString("Obsidian Dark"));
        QCOMPARE(reader->palette().color(QPalette::Base), QColor("#0B0D11"));

        QSignalSpy activation(reader, &ReaderView::readFrom);
        QTest::mouseClick(reader->viewport(), Qt::LeftButton, {}, textPoint(*reader, "Second"));
        QCOMPARE(activation.size(), 1);
        const auto selections = reader->extraSelections();
        QCOMPARE(selections.size(), 1);
        QCOMPARE(selections.at(0).cursor.selectedText(), QString("Second sentence."));
        QCOMPARE(selections.at(0).format.underlineColor(), QColor("#A855F7"));

        auto *bookmark = window.findChild<QPushButton *>("BookmarkPassage");
        QVERIFY(bookmark);
        bookmark->click();
        QTRY_VERIFY_WITH_TIMEOUT(library(libraryPath).value("entries").toArray().first().toObject()
                                     .value("bookmarks").toArray().size() == 1, 5000);
        const auto platform = QGuiApplication::platformName();
        if (offline->text() == "Offline ready" && platform != "offscreen" && platform != "minimal")
            QTRY_COMPARE_WITH_TIMEOUT(status->text(), QString("Finished narration"), 10000);
        window.close();
    }
    {
        MainWindow reopened(document);
        reopened.show();
        auto *reader = reopened.findChild<ReaderView *>();
        QTRY_VERIFY_WITH_TIMEOUT(!reader->extraSelections().isEmpty(), 5000);
        const auto selections = reader->extraSelections();
        QCOMPARE(selections.at(0).cursor.selectedText(), QString("Second sentence."));
    }
    qunsetenv("PHONON_LIBRARY_PATH");
}

void ReaderTests::runsOfflineOcrOnScannedPdf()
{
    QTemporaryDir directory;
    QVERIFY(directory.isValid());
    qputenv("PHONON_LIBRARY_PATH", directory.filePath("library.json").toUtf8());
    const auto path = directory.filePath("Scanned.pdf");
    {
        QImage scan(980, 260, QImage::Format_RGB32);
        scan.fill(Qt::white);
        QPainter text(&scan);
        text.setFont(QFont("Helvetica Neue", 44));
        text.drawText(QPoint(28, 120), "The scanner recovered this sentence.");
        text.end();
        QPdfWriter pdf(path);
        pdf.setResolution(72);
        QPainter output(&pdf);
        output.drawImage(QRect(40, 80, 500, 133), scan);
    }

    MainWindow window(path);
    window.show();
    auto *reader = window.findChild<ReaderView *>();
    auto *button = window.findChild<QPushButton *>("RunOcr");
    QVERIFY(reader && button);
    QTRY_VERIFY_WITH_TIMEOUT(reader->toPlainText().contains("Use offline OCR"), 5000);
    if (!button->isEnabled())
        QSKIP("No local OCR engine is installed.");
    button->click();
    QTRY_VERIFY_WITH_TIMEOUT(reader->toPlainText().contains("scanner recovered this sentence"), 60000);
    window.close();
    qunsetenv("PHONON_LIBRARY_PATH");
}

QTEST_MAIN(ReaderTests)
#include "reader_tests.moc"
