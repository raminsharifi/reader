#pragma once

#include <QJsonArray>
#include <QMainWindow>
#include <QPixmap>
#include <QStringList>

#include "playback.h"
#include "worker.h"

class QCheckBox;
class QComboBox;
class QLabel;
class QLineEdit;
class QListWidget;
class QPushButton;
class QProgressBar;
class QScrollArea;
class QSlider;
class QSplitter;
class QStackedWidget;
class QTreeWidget;
class QTreeWidgetItem;
class ReaderView;
struct Theme;

class MainWindow final : public QMainWindow {
    Q_OBJECT

public:
    explicit MainWindow(const QString &initialPath = {}, QWidget *parent = nullptr);

protected:
    bool eventFilter(QObject *object, QEvent *event) override;
    void dragEnterEvent(QDragEnterEvent *event) override;
    void dropEvent(QDropEvent *event) override;

private:
    void buildUi();
    QWidget *buildHeader();
    QWidget *buildSidebar();
    QWidget *buildWorkspace();
    QWidget *buildQueue();
    QWidget *buildTransport();
    void buildMenus();

    void initialize(const QString &initialPath);
    void setPreference(const QString &name, const QJsonValue &value);
    void chooseSpeechBackend();
    void refreshSpeechControls();
    QString voicePreference() const;
    void applyTheme();
    void refreshControls();
    void message(const QString &text);

    void chooseDocument();
    void openDocument(const QString &path);
    void populateDocument();
    void populateRecent(const QJsonArray &entries);
    void populateBookmarks(const QJsonArray &entries);
    void populateToc(QTreeWidgetItem *parent, const QJsonArray &entries);
    void showSection(int section, int chunk = 0, bool highlight = false);
    void updateReadingPosition(bool highlight);
    void navigate(int section, int chunk = 0, bool highlight = false);
    void updatePosition();
    void search();
    void addBookmark(int chunk);
    void removeBookmark(int section, int chunk);
    void exportSection();

    void updatePdfMode();
    void loadPdfPage();
    void resizePdfPage();
    void runOcr();

    void playPause();
    void readFrom(int chunk);
    void readSelection(const QString &text);
    void playActive();
    void shiftSentence(int delta);
    void shiftSection(int delta);
    void stop();
    void onPlaybackFinished();
    QPair<int, int> nextSentence(int delta, bool crossSection) const;
    QJsonObject speechRequest(const QString &text) const;

    QJsonObject section() const;
    QJsonArray chunks(int index) const;
    bool isPdf() const;
    QString titleAt(int index) const;

    Worker worker_;
    Playback playback_;
    const Theme *theme_ = nullptr;
    QJsonObject prefs_;
    QJsonObject document_;
    QJsonArray sections_;
    QStringList selection_;
    int selectionIndex_ = 0;
    int documentId_ = 0;
    int openRevision_ = 0;
    int renderRevision_ = 0;
    int searchRevision_ = 0;
    int speechRevision_ = 0;
    int sectionIndex_ = 0;
    int chunkIndex_ = 0;
    int exportId_ = 0;
    bool opening_ = false;
    bool recognizing_ = false;
    bool preparingModel_ = false;
    bool defaultWeightsReady_ = false;
    bool selectedModelCached_ = false;
    bool workerReady_ = false;
    bool ocrAvailable_ = false;
    bool fitWidth_ = false;
    double zoom_ = 1.0;
    double pixmapScale_ = 2.0;
    QPixmap pdfPixmap_;
    qint64 displayedSource_ = 0;

    QProgressBar *progress_ = nullptr;
    QPushButton *queueToggle_ = nullptr;
    QList<QWidget *> documentTools_;
    QLabel *status_ = nullptr;
    QLabel *ttsStatus_ = nullptr;
    QLabel *ocrStatus_ = nullptr;
    QLabel *cover_ = nullptr;
    QLabel *documentTitle_ = nullptr;
    QLabel *documentAuthor_ = nullptr;
    QLabel *documentDetails_ = nullptr;
    QLabel *fontSize_ = nullptr;
    QLabel *sectionTitle_ = nullptr;
    QLabel *sectionProgress_ = nullptr;
    QLabel *queueCount_ = nullptr;
    QLabel *pdfImage_ = nullptr;
    QLabel *pdfZoom_ = nullptr;
    QLabel *searchCount_ = nullptr;
    QLabel *speedLabel_ = nullptr;
    QLabel *volumeLabel_ = nullptr;
    QComboBox *themes_ = nullptr;
    QComboBox *voices_ = nullptr;
    QComboBox *pdfModes_ = nullptr;
    QLineEdit *customVoice_ = nullptr;
    QLineEdit *searchText_ = nullptr;
    QPushButton *openButton_ = nullptr;
    QPushButton *welcomeOpen_ = nullptr;
    QPushButton *play_ = nullptr;
    QPushButton *modelButton_ = nullptr;
    QPushButton *ocr_ = nullptr;
    QPushButton *export_ = nullptr;
    QCheckBox *autoAdvance_ = nullptr;
    QSlider *speed_ = nullptr;
    QSlider *volume_ = nullptr;
    QStackedWidget *center_ = nullptr;
    QSplitter *workspaceSplit_ = nullptr;
    QScrollArea *pdfScroll_ = nullptr;
    QWidget *pdfPanel_ = nullptr;
    QLabel *featuredTitle_ = nullptr;
    QLabel *featuredInfo_ = nullptr;
    QLabel *featuredLabel_ = nullptr;
    QLabel *recentLabel_ = nullptr;
    QWidget *queuePanel_ = nullptr;
    QTreeWidget *toc_ = nullptr;
    QListWidget *welcomeRecent_ = nullptr;
    QListWidget *recent_ = nullptr;
    QListWidget *bookmarks_ = nullptr;
    QListWidget *results_ = nullptr;
    QListWidget *queue_ = nullptr;
    ReaderView *reader_ = nullptr;
};
