#include "main_window.h"
#include "reader_view.h"
#include "theme.h"

#include <QComboBox>
#include <QDataStream>
#include <QDialog>
#include <QFile>
#include <QFileInfo>
#include <QImage>
#include <QJsonDocument>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QPainter>
#include <QPdfWriter>
#include <QProgressDialog>
#include <QPushButton>
#include <QRegularExpression>
#include <QScrollBar>
#include <QSignalSpy>
#include <QSlider>
#include <QTemporaryDir>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTimer>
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

QByteArray silentWav()
{
    QByteArray wav;
    QDataStream stream(&wav, QIODevice::WriteOnly);
    stream.setByteOrder(QDataStream::LittleEndian);
    const QByteArray samples(48000, '\0');
    stream.writeRawData("RIFF", 4);
    stream << quint32(36 + samples.size());
    stream.writeRawData("WAVEfmt ", 8);
    stream << quint32(16) << quint16(1) << quint16(1) << quint32(24000) << quint32(48000) << quint16(2) << quint16(16);
    stream.writeRawData("data", 4);
    stream << quint32(samples.size());
    stream.writeRawData(samples.constData(), samples.size());
    return wav;
}
}

class ReaderTests final : public QObject {
    Q_OBJECT

private slots:
    void warmEditorialStylesheet() {
        const auto &theme = Theme::get("light");
        QCOMPARE(theme.color("bg"), QColor("#FAF6F0"));
        QCOMPARE(theme.color("surface"), QColor("#E8D8C8"));
        QCOMPARE(theme.color("text"), QColor("#282321"));
        QCOMPARE(theme.color("progress"), QColor("#C17C60"));
        QCOMPARE(theme.color("primary"), QColor("#805747"));
        QVERIFY(theme.stylesheet().contains("QProgressBar#SectionProgress::chunk { background: #C17C60"));
        for (const auto &id : {"dark", "sepia", "light"})
            QVERIFY(!Theme::get(id).stylesheet().contains('@'));
    }

    void emptyLibraryShowsOpenAction() {
        QTemporaryDir dir;
        qputenv("PHONON_LIBRARY_PATH", dir.filePath("library.json").toUtf8());
        MainWindow window({});
        window.show();
        QTRY_VERIFY_WITH_TIMEOUT(window.findChild<QPushButton *>("WelcomeOpen")->isEnabled(), 5000);
        QVERIFY(window.findChild<QPushButton *>("WelcomeOpen")->isVisible());
        QVERIFY(!window.findChild<QListWidget *>("SpeechQueue")->isVisible());
        QVERIFY(!window.findChild<QPushButton *>("PlayPause")->isVisible());
        qunsetenv("PHONON_LIBRARY_PATH");
    }
    void clickReadsSentenceAndDragSelects();
    void opensPdfRendersAndPersistsPosition();
    void runsOfflineOcrOnScannedPdf();
    void speechSettingsRouteNarrationToServer();
    void speechSettingsRouteNarrationToServer_data();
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
        QVERIFY(window.findChild<QPushButton *>("PlayPause")->isVisible());
        QCOMPARE(theme->currentText(), QString("Warm Editorial"));
        QCOMPARE(reader->palette().color(QPalette::Base), QColor("#FAF6F0"));

        QSignalSpy activation(reader, &ReaderView::readFrom);
        QTest::mouseClick(reader->viewport(), Qt::LeftButton, {}, textPoint(*reader, "Second"));
        QCOMPARE(activation.size(), 1);
        const auto selections = reader->extraSelections();
        QCOMPARE(selections.size(), 1);
        QCOMPARE(selections.at(0).cursor.selectedText(), QString("Second sentence."));
        QCOMPARE(selections.at(0).format.underlineColor(), QColor("#70402E"));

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
        MainWindow reopened({});
        reopened.show();
        auto *resume = reopened.findChild<QPushButton *>("WelcomeOpen");
        QVERIFY(resume);
        QTRY_COMPARE_WITH_TIMEOUT(QFileInfo(resume->property("path").toString()).canonicalFilePath(),
                                  QFileInfo(document).canonicalFilePath(), 5000);
        QTest::mouseClick(resume, Qt::LeftButton);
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

void ReaderTests::speechSettingsRouteNarrationToServer_data()
{
    QTest::addColumn<bool>("native");
    QTest::addColumn<bool>("managed");
    QTest::newRow("reader speech API") << false << false;
    QTest::newRow("preconfigured audio.cpp") << true << false;
    QTest::newRow("downloadable audio.cpp package") << true << true;
}

void ReaderTests::speechSettingsRouteNarrationToServer()
{
    QFETCH(bool, native);
    QFETCH(bool, managed);
    const auto modelId = managed ? QString("kitten_tts_2_mini_f32") : QString("owner/model");
    QTcpServer server;
    QVERIFY(server.listen(QHostAddress::LocalHost));
    const auto backend = QString("http://127.0.0.1:%1").arg(server.serverPort());
    QList<QJsonObject> modelRequests;
    QList<QJsonObject> speechRequests;
    QList<QJsonObject> installs;
    QList<QJsonObject> registrations;
    int modelLists = 0;
    int statusChecks = 0;
    bool progressSeen = false;
    connect(&server, &QTcpServer::newConnection, &server, [&] {
        auto *socket = server.nextPendingConnection();
        connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
        connect(socket, &QTcpSocket::readyRead, socket, [&, socket, packet = QByteArray{}]() mutable {
            packet += socket->readAll();
            const qsizetype headerEnd = packet.indexOf("\r\n\r\n");
            if (headerEnd < 0)
                return;
            const qsizetype bodyStart = headerEnd + 4;
            const QRegularExpression lengthPattern("content-length: (\\d+)", QRegularExpression::CaseInsensitiveOption);
            const qsizetype length = lengthPattern.match(QString::fromLatin1(packet.left(headerEnd))).captured(1).toInt();
            if (packet.size() < bodyStart + length)
                return;
            const auto request = QJsonDocument::fromJson(packet.mid(bodyStart, length)).object();
            const auto requestLine = packet.left(packet.indexOf("\r\n"));
            const bool load = requestLine.startsWith("POST /api/speech/model ");
            QByteArray status = "200 OK";
            QByteArray contentType = "application/json";
            QByteArray response;
            if (load) {
                modelRequests.append(request);
                if (native) {
                    status = "404 Not Found";
                    response = R"({"error":{"message":"Unknown endpoint"}})";
                } else {
                    response = R"({"repo":"owner/model","engine":"transformers","device":"cuda","revision":"fixture","voices":["default"]})";
                }
            } else if (requestLine.startsWith("GET /v1/models ")) {
                ++modelLists;
                response = managed
                    ? R"({"data":[{"id":"other/asr","task":"asr","mode":"offline"}]})"
                    : R"({"data":[{"id":"other/asr","task":"asr","mode":"offline"},{"id":"owner/model","task":"tts","mode":"offline"},{"id":"owner/a-very-long-multilingual-speech-model-name-with-several-words-that-needs-a-second-line-to-display-the-full-name","task":"tts","mode":"offline"}]})";
            } else if (requestLine.startsWith("GET /v1/ui/models/package-sizes ")) {
                if (managed) {
                    response = R"({"data":[{"id":"kitten_tts_2_mini_f32","load_target":{"family":"kitten_tts"},"installed":false},{"id":"pocket_tts_english_q8_0","load_target":{"family":"pocket_tts"},"installed":true},{"id":"whisper","load_target":{"family":"asr"},"installed":false}]})";
                } else {
                    status = "403 Forbidden";
                    response = R"({"error":{"message":"Model management is disabled"}})";
                }
            } else if (requestLine.startsWith("GET /v1/ui/models/install-status?")) {
                if (++statusChecks == 1)
                    response = R"({"state":"idle"})";
                else if (!progressSeen)
                    response = R"({"state":"running","progress_percent":38})";
                else
                    response = R"({"state":"complete","progress_percent":100})";
            } else if (requestLine.startsWith("POST /v1/ui/models/install ")) {
                installs.append(request);
                response = R"({"state":"running","progress_percent":38})";
            } else if (requestLine.startsWith("POST /v1/models/load ")) {
                registrations.append(request);
                response = "{}";
            } else if (requestLine.startsWith("GET /health ")) {
                response = managed ? R"({"backend":"cuda","version":"0.9.8","ui_management":true})"
                                   : R"({"backend":"cuda","version":"0.9.8"})";
            } else if (requestLine.startsWith("GET /v1/audio/voices?")) {
                response = R"({"voices":[]})";
            } else {
                if (request.value("input") != "Ready to read.")
                    speechRequests.append(request);
                contentType = "audio/wav";
                response = silentWav();
            }
            socket->write("HTTP/1.1 " + status + "\r\nConnection: close\r\nContent-Type: " + contentType
                          + "\r\nContent-Length: " + QByteArray::number(response.size()) + "\r\n\r\n" + response);
            socket->disconnectFromHost();
        });
    });

    QTemporaryDir directory;
    QVERIFY(directory.isValid());
    const auto libraryPath = directory.filePath("library.json");
    qputenv("PHONON_LIBRARY_PATH", libraryPath.toUtf8());
    QFile preferences(libraryPath);
    QVERIFY(preferences.open(QIODevice::WriteOnly));
    preferences.write(R"({"preferences":{"volume":0,"auto_advance_sections":false}})");
    preferences.close();
    const auto path = directory.filePath("Speech Settings.pdf");
    writePdf(path);
    MainWindow window(path);
    window.show();
    auto *reader = window.findChild<ReaderView *>();
    auto *modelButton = window.findChild<QPushButton *>("SpeechModelButton");
    QVERIFY(reader && modelButton);
    QTRY_VERIFY_WITH_TIMEOUT(reader->toPlainText().contains("Second sentence."), 5000);
    QTimer::singleShot(0, &window, [&] {
        auto *dialog = window.findChild<QDialog *>("SpeechSettingsDialog");
        if (!dialog)
            return;
        dialog->findChild<QLineEdit *>("SpeechBackendUrl")->setText(backend);
        auto *repo = dialog->findChild<QLineEdit *>("SpeechModelRepo");
        if (native) {
            auto *models = dialog->findChild<QListWidget *>("SpeechModelList");
            dialog->findChild<QPushButton *>("SpeechModelBrowse")->click();
            bool listed = QTest::qWaitFor([&] { return models && models->count() == 2; }, 4000);
            if (!listed) {
                dialog->reject();
                QFAIL("The speech model list did not load.");
            }
            if (!installs.isEmpty()) {
                dialog->reject();
                QFAIL("Browsing the catalog started a download.");
            }
            // Catalog ordering depends on installation status, fit and the display name.
            const int row = models->item(0)->data(Qt::UserRole).toString() == modelId ? 0 : 1;
            auto *item = models->item(row);
            if (item->data(Qt::UserRole).toString() != modelId) {
                dialog->reject();
                QFAIL("The requested model package was missing.");
            }
            if (!managed && models->visualItemRect(models->item(1 - row)).height() <= models->visualItemRect(item).height()) {
                dialog->reject();
                QFAIL("The long model name did not wrap to another line.");
            }
            QTest::mouseClick(models->viewport(), Qt::LeftButton, {}, models->visualItemRect(item).center());
        } else {
            repo->setText("owner/model");
        }
        if (!native)
            dialog->accept();
    });
    modelButton->click();
    if (managed) {
        auto *progress = window.findChild<QProgressDialog *>("SpeechModelProgress");
        QVERIFY(progress);
        QTRY_COMPARE_WITH_TIMEOUT(progress->value(), 38, 3000);
        QVERIFY(progress->labelText().contains("Downloading"));
        progressSeen = true;
    }
    QTRY_VERIFY_WITH_TIMEOUT(modelButton->toolTip().contains("CUDA"), 5000);
    QCOMPARE(modelRequests.size(), 1);
    QCOMPARE(modelLists, native ? 2 : 0);
    QCOMPARE(modelRequests[0].value("repo").toString(), modelId);
    QCOMPARE(installs.size(), managed ? 1 : 0);
    QCOMPARE(registrations.size(), managed ? 1 : 0);
    if (managed) {
        QCOMPARE(installs[0].value("id").toString(), modelId);
        QCOMPARE(registrations[0].value("package_id").toString(), modelId);
    }
    QCOMPARE(library(libraryPath).value("preferences").toObject().value("speech_backend").toString(), backend);

    QTest::mouseClick(reader->viewport(), Qt::LeftButton, {}, textPoint(*reader, "Second"));
    QTRY_VERIFY_WITH_TIMEOUT(!speechRequests.isEmpty(), 5000);
    QCOMPARE(speechRequests[0].value(native ? "model" : "repo").toString(), modelId);
    QCOMPARE(speechRequests[0].value(native ? "input" : "text").toString(), QString("Second sentence."));
#if QT_VERSION >= QT_VERSION_CHECK(6, 10, 0)
    const auto platform = QGuiApplication::platformName();
    if (!native && platform != "offscreen" && platform != "minimal") {
        QMediaPlayer probe;
        if (probe.pitchCompensationAvailability() != QMediaPlayer::PitchCompensationAvailability::Unavailable) {
            auto *status = window.findChild<QLabel *>("ReaderStatus");
            auto *speed = window.findChild<QSlider *>("NarrationSpeed");
            QVERIFY(status && speed);
            QTRY_COMPARE_WITH_TIMEOUT(status->text(), QString("Playing"), 5000);
            speed->setValue(150);
            QCOMPARE(status->text(), QString("Playing"));
            QTRY_COMPARE_WITH_TIMEOUT(status->text(), QString("Finished narration"), 5000);
            QCOMPARE(speechRequests.size(), 1);
        }
    }
#endif
    window.close();
    qunsetenv("PHONON_LIBRARY_PATH");
}

QTEST_MAIN(ReaderTests)
#include "reader_tests.moc"
