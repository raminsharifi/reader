#include "main_window.h"

#include "reader_view.h"
#include "theme.h"

#include <QAction>
#include <QActionGroup>
#include <QApplication>
#include <QCheckBox>
#include <QComboBox>
#include <QDir>
#include <QDialog>
#include <QDialogButtonBox>
#include <QDragEnterEvent>
#include <QFileDialog>
#include <QFileInfo>
#include <QFormLayout>
#include <QFrame>
#include <QHBoxLayout>
#include <QKeyEvent>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMenuBar>
#include <QMessageBox>
#include <QMimeData>
#include <QPointer>
#include <QProgressDialog>
#include <QPushButton>
#include <QScrollArea>
#include <QSignalBlocker>
#include <QSlider>
#include <QSplitter>
#include <QStackedWidget>
#include <QStyle>
#include <QStyledItemDelegate>
#include <QStyleOptionViewItem>
#include <QTabWidget>
#include <QTreeWidget>
#include <QVBoxLayout>
#include <algorithm>

namespace {
class ModelNameDelegate final : public QStyledItemDelegate {
public:
    explicit ModelNameDelegate(QListWidget *list) : QStyledItemDelegate(list), list_(list) {}

    QSize sizeHint(const QStyleOptionViewItem &option, const QModelIndex &index) const override
    {
        auto wrapped = option;
        wrapped.rect = list_->viewport()->rect();
        return QStyledItemDelegate::sizeHint(wrapped, index);
    }

private:
    QListWidget *list_;
};

QLabel *label(const QString &text, const char *role = nullptr)
{
    auto *result = new QLabel(text);
    result->setTextFormat(Qt::PlainText);
    if (role)
        result->setProperty("role", role);
    return result;
}

QFrame *frame(const char *name)
{
    auto *result = new QFrame;
    result->setObjectName(name);
    return result;
}

QPushButton *button(const QString &text, const char *variant = nullptr)
{
    auto *result = new QPushButton(text);
    if (variant)
        result->setProperty("variant", variant);
    return result;
}

void restyle(QWidget *widget, const char *property, const QVariant &value)
{
    widget->setProperty(property, value);
    widget->style()->unpolish(widget);
    widget->style()->polish(widget);
    widget->update();
}

QByteArray decoded(const QJsonValue &value)
{
    return QByteArray::fromBase64(value.toString().toLatin1());
}

bool supported(const QUrl &url)
{
    if (!url.isLocalFile())
        return false;
    const QString suffix = QFileInfo(url.toLocalFile()).suffix().toLower();
    return suffix == "epub" || suffix == "pdf";
}

const QStringList themeIds{"dark", "light", "sepia"};
}

MainWindow::MainWindow(const QString &initialPath, QWidget *parent)
    : QMainWindow(parent), playback_(worker_)
{
    setWindowTitle(tr("Phonon Document Reader"));
    setAcceptDrops(true);
    resize(1300, 820);
    setMinimumSize(980, 600);
    prefs_ = {
        {"theme", "dark"}, {"font_size", 16}, {"voice", "Easton"},
        {"speed", 1.0}, {"volume", 1.0}, {"pdf_view_mode", "split"},
        {"auto_advance_sections", true}, {"auto_ocr_scanned_pdf", false},
    };
    buildUi();
    applyTheme();
    refreshControls();
    qApp->installEventFilter(this);

    connect(&worker_, &Worker::failed, this, [this](const QString &error) {
        workerReady_ = false;
        refreshControls();
        message(error);
    });
    connect(&worker_, &Worker::progress, this, [this](int id, int done, int total) {
        if (id == exportId_)
            message(tr("Exporting WAV · %1 of %2").arg(done).arg(total));
    });
    connect(&playback_, &Playback::failed, this, &MainWindow::message);
    connect(&playback_, &Playback::finished, this, &MainWindow::onPlaybackFinished);
    connect(&playback_, &Playback::stateChanged, this, [this] {
        const auto state = playback_.state();
        const bool active = state == Playback::State::Playing || state == Playback::State::Buffering;
        play_->setText(active ? tr("Pause") : tr("Play"));
        if (state == Playback::State::Buffering)
            message(tr("Generating narration…"));
        else if (state == Playback::State::Playing)
            message(tr("Playing"));
        else if (state == Playback::State::Paused)
            message(tr("Paused"));
    });
    worker_.start();
    initialize(initialPath);
}

void MainWindow::buildUi()
{
    auto *root = new QWidget;
    auto *layout = new QVBoxLayout(root);
    layout->setContentsMargins(0, 0, 0, 0);
    layout->setSpacing(10);
    layout->addWidget(buildHeader());

    auto *body = new QSplitter;
    body->setChildrenCollapsible(false);
    body->addWidget(buildSidebar());
    body->addWidget(buildWorkspace());
    queuePanel_ = buildQueue();
    body->addWidget(queuePanel_);
    body->setStretchFactor(1, 1);
    body->setSizes({250, 750, 270});
    layout->addWidget(body, 1);
    layout->addWidget(buildTransport());
    setCentralWidget(root);
    buildMenus();
}

QWidget *MainWindow::buildHeader()
{
    auto *header = frame("TopHeaderBar");
    auto *row = new QHBoxLayout(header);
    row->setContentsMargins(12, 8, 12, 8);
    row->addWidget(label(tr("Phonon Reader"), "title"));

    ttsStatus_ = label(tr("Starting…"));
    ocrStatus_ = label(tr("Offline OCR"));
    ttsStatus_->setObjectName("OfflineStatus");
    ttsStatus_->setProperty("badge", "neutral");
    ocrStatus_->setProperty("badge", "ok");
    ocrStatus_->hide();
    row->addWidget(ttsStatus_);
    row->addWidget(ocrStatus_);

    openButton_ = button(tr("Open…"), "primary");
    openButton_->setToolTip(tr("Open an EPUB or PDF"));
    row->addWidget(openButton_);
    connect(openButton_, &QPushButton::clicked, this, &MainWindow::chooseDocument);
    auto *fromStart = button(tr("Read from Start"));
    row->addWidget(fromStart);
    connect(fromStart, &QPushButton::clicked, this, [this] { readFrom(0); });
    auto *selection = button(tr("Read Selection"));
    row->addWidget(selection);
    connect(selection, &QPushButton::clicked, this, [this] { readSelection(reader_->selectionText()); });
    auto *mark = button(tr("Bookmark"));
    mark->setObjectName("BookmarkPassage");
    row->addWidget(mark);
    connect(mark, &QPushButton::clicked, this, [this] { addBookmark(chunkIndex_); });
    export_ = button(tr("Export WAV…"));
    row->addWidget(export_);
    connect(export_, &QPushButton::clicked, this, &MainWindow::exportSection);
    row->addStretch();

    themes_ = new QComboBox;
    themes_->setObjectName("ThemeSelector");
    for (const auto &id : themeIds)
        themes_->addItem(Theme::get(id).label, id);
    row->addWidget(themes_);
    connect(themes_, &QComboBox::currentIndexChanged, this, [this] {
        setPreference("theme", themes_->currentData().toString());
        applyTheme();
    });

    auto *smaller = button(QStringLiteral("−"));
    auto *larger = button("+");
    fontSize_ = label("16 pt", "muted");
    row->addWidget(smaller);
    row->addWidget(fontSize_);
    row->addWidget(larger);
    for (auto *control : {smaller, larger}) {
        connect(control, &QPushButton::clicked, this, [this, control, larger] {
            const int size = std::clamp(prefs_.value("font_size").toInt(16) + (control == larger ? 2 : -2), 11, 32);
            setPreference("font_size", size);
            applyTheme();
        });
    }

    auto *queueToggle = button(tr("Queue"));
    queueToggle->setCheckable(true);
    queueToggle->setChecked(true);
    row->addWidget(queueToggle);
    connect(queueToggle, &QPushButton::toggled, this, [this](bool visible) { queuePanel_->setVisible(visible); });
    return header;
}

QWidget *MainWindow::buildSidebar()
{
    auto *tabs = new QTabWidget;
    tabs->setMinimumWidth(200);

    auto *contents = new QWidget;
    auto *layout = new QVBoxLayout(contents);
    auto *metadata = frame("MetadataCard");
    auto *metaLayout = new QHBoxLayout(metadata);
    cover_ = label(QString());
    cover_->setAlignment(Qt::AlignCenter);
    cover_->setFixedSize(52, 70);
    metaLayout->addWidget(cover_);
    auto *description = new QVBoxLayout;
    documentTitle_ = label(tr("No document open"), "title");
    documentTitle_->setWordWrap(true);
    documentAuthor_ = label({}, "muted");
    documentAuthor_->setWordWrap(true);
    documentDetails_ = label({}, "muted");
    documentDetails_->setWordWrap(true);
    for (auto *item : {documentTitle_, documentAuthor_, documentDetails_})
        description->addWidget(item);
    metaLayout->addLayout(description, 1);
    layout->addWidget(metadata);
    toc_ = new QTreeWidget;
    toc_->setObjectName("ContentsTree");
    toc_->setHeaderHidden(true);
    layout->addWidget(toc_, 1);
    connect(toc_, &QTreeWidget::itemClicked, this, [this](QTreeWidgetItem *item) {
        navigate(item->data(0, Qt::UserRole).toInt());
    });
    auto *nav = new QHBoxLayout;
    auto *previous = button(tr("Previous"));
    auto *next = button(tr("Next"));
    nav->addWidget(previous);
    nav->addWidget(next);
    layout->addLayout(nav);
    connect(previous, &QPushButton::clicked, this, [this] { shiftSection(-1); });
    connect(next, &QPushButton::clicked, this, [this] { shiftSection(1); });
    tabs->addTab(contents, tr("Contents"));

    auto *library = new QWidget;
    auto *libraryLayout = new QVBoxLayout(library);
    recent_ = new QListWidget;
    bookmarks_ = new QListWidget;
    for (auto *list : {recent_, bookmarks_}) {
        list->setWordWrap(true);
        list->setContextMenuPolicy(Qt::CustomContextMenu);
    }
    libraryLayout->addWidget(label(tr("Recent Documents"), "title"));
    libraryLayout->addWidget(recent_, 1);
    libraryLayout->addWidget(label(tr("Bookmarks"), "title"));
    libraryLayout->addWidget(bookmarks_, 1);
    connect(recent_, &QListWidget::itemClicked, this, [this](QListWidgetItem *item) {
        openDocument(item->data(Qt::UserRole).toString());
    });
    connect(bookmarks_, &QListWidget::itemClicked, this, [this](QListWidgetItem *item) {
        navigate(item->data(Qt::UserRole).toInt(), item->data(Qt::UserRole + 1).toInt(), true);
    });
    connect(bookmarks_, &QWidget::customContextMenuRequested, this, [this](const QPoint &point) {
        const auto *item = bookmarks_->itemAt(point);
        if (!item)
            return;
        const int section = item->data(Qt::UserRole).toInt();
        const int chunk = item->data(Qt::UserRole + 1).toInt();
        QMenu menu(this);
        auto *remove = menu.addAction(tr("Remove Bookmark"));
        if (menu.exec(bookmarks_->viewport()->mapToGlobal(point)) == remove)
            removeBookmark(section, chunk);
    });
    connect(recent_, &QWidget::customContextMenuRequested, this, [this](const QPoint &point) {
        const auto *item = recent_->itemAt(point);
        if (!item)
            return;
        const QString path = item->data(Qt::UserRole).toString();
        QMenu menu(this);
        auto *remove = menu.addAction(tr("Remove from Recent Documents"));
        if (menu.exec(recent_->viewport()->mapToGlobal(point)) == remove) {
            worker_.request("remove_recent", {{"path", path}}, [this](const QJsonObject &reply, const QString &error) {
                if (error.isEmpty())
                    populateRecent(reply.value("recent").toArray());
                else
                    message(error);
            });
        }
    });
    tabs->addTab(library, tr("Library"));

    auto *searchTab = new QWidget;
    auto *searchLayout = new QVBoxLayout(searchTab);
    searchText_ = new QLineEdit;
    searchText_->setPlaceholderText(tr("Search this document"));
    auto *submit = button(tr("Search"));
    results_ = new QListWidget;
    results_->setWordWrap(true);
    searchCount_ = label({}, "muted");
    searchLayout->addWidget(searchText_);
    searchLayout->addWidget(submit);
    searchLayout->addWidget(searchCount_);
    searchLayout->addWidget(results_, 1);
    connect(searchText_, &QLineEdit::returnPressed, this, &MainWindow::search);
    connect(submit, &QPushButton::clicked, this, &MainWindow::search);
    connect(results_, &QListWidget::itemClicked, this, [this](QListWidgetItem *item) {
        navigate(item->data(Qt::UserRole).toInt(), item->data(Qt::UserRole + 1).toInt(), true);
    });
    tabs->addTab(searchTab, tr("Search"));
    return tabs;
}

QWidget *MainWindow::buildWorkspace()
{
    center_ = new QStackedWidget;
    auto *welcome = frame("WelcomeCard");
    auto *welcomeLayout = new QVBoxLayout(welcome);
    welcomeLayout->setContentsMargins(28, 24, 28, 24);
    welcomeLayout->addStretch();
    auto *heading = label(tr("Phonon Document Reader"), "welcomeTitle");
    heading->setAlignment(Qt::AlignCenter);
    welcomeLayout->addWidget(heading);
    auto *intro = label(tr("Open an EPUB or PDF to read aloud offline."), "muted");
    intro->setAlignment(Qt::AlignCenter);
    welcomeLayout->addWidget(intro);
    welcomeOpen_ = button(tr("Open an EPUB or PDF…"), "primary");
    welcomeLayout->addWidget(welcomeOpen_, 0, Qt::AlignHCenter);
    connect(welcomeOpen_, &QPushButton::clicked, this, &MainWindow::chooseDocument);
    welcomeLayout->addSpacing(16);
    welcomeLayout->addWidget(label(tr("Recent Documents"), "title"));
    welcomeRecent_ = new QListWidget;
    welcomeRecent_->setMaximumHeight(180);
    welcomeLayout->addWidget(welcomeRecent_);
    welcomeLayout->addStretch();
    connect(welcomeRecent_, &QListWidget::itemClicked, this, [this](QListWidgetItem *item) {
        openDocument(item->data(Qt::UserRole).toString());
    });
    center_->addWidget(welcome);

    auto *work = new QWidget;
    auto *layout = new QVBoxLayout(work);
    layout->setContentsMargins(0, 0, 0, 0);
    auto *toolbar = frame("SectionHeaderBar");
    auto *row = new QHBoxLayout(toolbar);
    sectionTitle_ = label({}, "sectionTitle");
    sectionProgress_ = label({}, "muted");
    pdfModes_ = new QComboBox;
    pdfModes_->addItem(tr("Split View"), "split");
    pdfModes_->addItem(tr("Text View"), "text");
    pdfModes_->addItem(tr("Page View"), "page");
    ocr_ = button(tr("Run OCR"));
    ocr_->setObjectName("RunOcr");
    row->addWidget(sectionTitle_, 1);
    row->addWidget(sectionProgress_);
    row->addWidget(pdfModes_);
    row->addWidget(ocr_);
    layout->addWidget(toolbar);
    connect(pdfModes_, &QComboBox::currentIndexChanged, this, [this] {
        setPreference("pdf_view_mode", pdfModes_->currentData().toString());
        updatePdfMode();
    });
    connect(ocr_, &QPushButton::clicked, this, &MainWindow::runOcr);

    workspaceSplit_ = new QSplitter;
    workspaceSplit_->setChildrenCollapsible(false);
    reader_ = new ReaderView;
    workspaceSplit_->addWidget(reader_);
    connect(reader_, &ReaderView::readFrom, this, &MainWindow::readFrom);
    connect(reader_, &ReaderView::readSelection, this, &MainWindow::readSelection);
    connect(reader_, &ReaderView::bookmark, this, &MainWindow::addBookmark);

    pdfPanel_ = new QWidget;
    auto *pdfLayout = new QVBoxLayout(pdfPanel_);
    pdfLayout->setContentsMargins(0, 0, 0, 0);
    auto *pdfToolbar = frame("PdfToolbar");
    auto *pdfButtons = new QHBoxLayout(pdfToolbar);
    auto *out = button(QStringLiteral("−"));
    auto *in = button("+");
    auto *fit = button(tr("Fit Width"));
    fit->setCheckable(true);
    pdfZoom_ = label("100%", "muted");
    for (auto *control : {out, in, fit}) {
        connect(control, &QPushButton::clicked, this, [this, control, in, fit] {
            if (control != fit) {
                fit->setChecked(false);
                zoom_ = std::clamp(zoom_ + (control == in ? 0.25 : -0.25), 0.5, 3.0);
            }
            fitWidth_ = fit->isChecked();
            resizePdfPage();
            if (!fitWidth_ && zoom_ * devicePixelRatioF() > pixmapScale_ + 0.25)
                loadPdfPage();
        });
    }
    pdfButtons->addWidget(out);
    pdfButtons->addWidget(pdfZoom_);
    pdfButtons->addWidget(in);
    pdfButtons->addWidget(fit);
    pdfButtons->addStretch();
    pdfLayout->addWidget(pdfToolbar);

    pdfScroll_ = new QScrollArea;
    pdfScroll_->setObjectName("PdfScrollArea");
    pdfScroll_->setAlignment(Qt::AlignCenter);
    pdfImage_ = label({});
    pdfImage_->setObjectName("PdfPageImage");
    pdfImage_->setAlignment(Qt::AlignCenter);
    pdfScroll_->setWidget(pdfImage_);
    pdfScroll_->viewport()->installEventFilter(this);
    pdfLayout->addWidget(pdfScroll_, 1);
    workspaceSplit_->addWidget(pdfPanel_);
    workspaceSplit_->setSizes({500, 500});
    layout->addWidget(workspaceSplit_, 1);
    center_->addWidget(work);
    return center_;
}

QWidget *MainWindow::buildQueue()
{
    auto *panel = frame("QueuePanel");
    panel->setMinimumWidth(210);
    auto *layout = new QVBoxLayout(panel);
    auto *header = new QHBoxLayout;
    header->addWidget(label(tr("Speech Queue"), "title"), 1);
    queueCount_ = label("0 / 0", "muted");
    header->addWidget(queueCount_);
    layout->addLayout(header);
    queue_ = new QListWidget;
    queue_->setObjectName("SpeechQueue");
    queue_->setWordWrap(true);
    queue_->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    layout->addWidget(queue_, 1);
    connect(queue_, &QListWidget::itemClicked, this, [this](QListWidgetItem *item) { readFrom(queue_->row(item)); });
    return panel;
}

QWidget *MainWindow::buildTransport()
{
    auto *bar = frame("TransportBar");
    auto *row = new QHBoxLayout(bar);
    row->setContentsMargins(12, 8, 12, 8);
    auto add = [this, row](const QString &text, const QString &tip, auto handler) {
        auto *control = button(text);
        control->setToolTip(tip);
        row->addWidget(control);
        connect(control, &QPushButton::clicked, this, handler);
        return control;
    };

    add(QStringLiteral("⏮"), tr("Previous chapter or page"), [this] { shiftSection(-1); });
    add(QStringLiteral("⏪"), tr("Previous sentence"), [this] { shiftSentence(-1); });
    play_ = add(tr("Play"), tr("Play or pause narration"), [this] { playPause(); });
    play_->setObjectName("PlayPause");
    play_->setMinimumWidth(80);
    play_->setProperty("variant", "primary");
    add(QStringLiteral("■"), tr("Stop"), [this] { stop(); });
    add(QStringLiteral("⏩"), tr("Next sentence"), [this] { shiftSentence(1); });
    add(QStringLiteral("⏭"), tr("Next chapter or page"), [this] { shiftSection(1); });
    status_ = label(tr("Starting…"), "muted");
    status_->setObjectName("ReaderStatus");
    status_->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
    row->addWidget(status_, 1);

    modelButton_ = button(tr("Model…"));
    modelButton_->setObjectName("SpeechModelButton");
    row->addWidget(modelButton_);
    connect(modelButton_, &QPushButton::clicked, this, &MainWindow::chooseSpeechBackend);

    row->addWidget(label(tr("Voice"), "muted"));
    voices_ = new QComboBox;
    voices_->addItem("Easton", "Easton");
    voices_->addItem(tr("Default"), "default");
    voices_->addItem(tr("Custom…"), "custom");
    row->addWidget(voices_);
    customVoice_ = new QLineEdit;
    customVoice_->setMaximumWidth(110);
    customVoice_->setPlaceholderText(tr("Voice ID"));
    customVoice_->hide();
    row->addWidget(customVoice_);
    connect(voices_, &QComboBox::currentIndexChanged, this, [this] {
        const QString voice = voices_->currentData().toString();
        customVoice_->setVisible(voice == "custom");
        if (voice != "custom")
            setPreference(voicePreference(), voice);
    });
    connect(customVoice_, &QLineEdit::editingFinished, this, [this] {
        const auto voice = customVoice_->text().trimmed();
        if (!voice.isEmpty())
            setPreference(voicePreference(), voice);
    });

    row->addWidget(label(tr("Speed"), "muted"));
    speed_ = new QSlider(Qt::Horizontal);
    speed_->setRange(50, 200);
    speed_->setFixedWidth(82);
    speed_->setValue(100);
    row->addWidget(speed_);
    speedLabel_ = label("1.00×", "muted");
    row->addWidget(speedLabel_);
    connect(speed_, &QSlider::valueChanged, this, [this](int value) {
        const double speed = value / 100.0;
        speedLabel_->setText(tr("%1×").arg(speed, 0, 'f', 2));
        setPreference("speed", speed);
    });

    row->addWidget(label(tr("Volume"), "muted"));
    volume_ = new QSlider(Qt::Horizontal);
    volume_->setRange(0, 100);
    volume_->setFixedWidth(72);
    volume_->setValue(100);
    row->addWidget(volume_);
    volumeLabel_ = label("100%", "muted");
    row->addWidget(volumeLabel_);
    connect(volume_, &QSlider::valueChanged, this, [this](int value) {
        playback_.setVolume(value / 100.0f);
        volumeLabel_->setText(tr("%1%").arg(value));
        setPreference("volume", value / 100.0);
    });
    autoAdvance_ = new QCheckBox(tr("Auto-advance"));
    autoAdvance_->setChecked(true);
    row->addWidget(autoAdvance_);
    connect(autoAdvance_, &QCheckBox::toggled, this, [this](bool checked) {
        setPreference("auto_advance_sections", checked);
    });
    return bar;
}

void MainWindow::buildMenus()
{
    auto *file = menuBar()->addMenu(tr("&File"));
    auto *playback = menuBar()->addMenu(tr("&Playback"));
    auto *view = menuBar()->addMenu(tr("&View"));
    auto add = [this](QMenu *menu, const QString &label, const QKeySequence &key, auto handler) {
        auto *action = menu->addAction(label);
        action->setShortcut(key);
        connect(action, &QAction::triggered, this, handler);
        return action;
    };
    add(file, tr("Open EPUB or PDF…"), QKeySequence::Open, [this] { chooseDocument(); });
    add(file, tr("Export Section WAV…"), QKeySequence("Ctrl+E"), [this] { exportSection(); });
    add(file, tr("Close Window"), QKeySequence::Close, [this] { close(); });
    add(playback, tr("Play or Pause"), {}, [this] { playPause(); });
    add(playback, tr("Stop"), QKeySequence("Escape"), [this] { stop(); });
    add(playback, tr("Speech Model and Backend…"), {}, [this] { chooseSpeechBackend(); });
    add(playback, tr("Previous Sentence"), QKeySequence("Ctrl+["), [this] { shiftSentence(-1); });
    add(playback, tr("Next Sentence"), QKeySequence("Ctrl+]"), [this] { shiftSentence(1); });
    add(playback, tr("Previous Chapter or Page"), QKeySequence("Alt+Left"), [this] { shiftSection(-1); });
    add(playback, tr("Next Chapter or Page"), QKeySequence("Alt+Right"), [this] { shiftSection(1); });
    add(view, tr("Bookmark Passage"), QKeySequence("Ctrl+D"), [this] { addBookmark(chunkIndex_); });
    add(view, tr("Run Offline OCR"), QKeySequence("Ctrl+Shift+O"), [this] { runOcr(); });
    auto *autoOcr = add(view, tr("Automatically OCR Scanned PDFs"), {}, [this](bool enabled) {
        setPreference("auto_ocr_scanned_pdf", enabled);
        if (enabled && isPdf() && section().value("needs_ocr").toBool())
            runOcr();
    });
    autoOcr->setObjectName("AutoOcrAction");
    autoOcr->setCheckable(true);

    for (int change : {-2, 2}) {
        auto *fontAction = add(view, change > 0 ? tr("Increase Text Size") : tr("Decrease Text Size"),
                               QKeySequence(change > 0 ? "Ctrl+=" : "Ctrl+-"), [this, change] {
            setPreference("font_size", std::clamp(prefs_.value("font_size").toInt(16) + change, 11, 32));
            applyTheme();
        });
        if (change > 0)
            fontAction->setShortcuts({QKeySequence("Ctrl+="), QKeySequence("Ctrl++")});
    }
}

void MainWindow::initialize(const QString &initialPath)
{
    worker_.request("init", {}, [this, initialPath](const QJsonObject &reply, const QString &error) {
        if (!error.isEmpty()) {
            message(error);
            return;
        }
        const auto saved = reply.value("preferences").toObject();
        for (auto setting = saved.begin(); setting != saved.end(); ++setting)
            prefs_.insert(setting.key(), setting.value());
        workerReady_ = true;
        ocrAvailable_ = !reply.value("ocr_engines").toArray().isEmpty();
        ocrStatus_->setVisible(ocrAvailable_);
        defaultWeightsReady_ = reply.value("weights_ready").toBool();
        selectedModelCached_ = reply.value("selected_model_cached").toBool();
        refreshSpeechControls();
        {
            QSignalBlocker themeBlock(themes_);
            QSignalBlocker modeBlock(pdfModes_);
            const auto &theme = Theme::get(prefs_.value("theme").toString());
            themes_->setCurrentIndex(themes_->findData(theme.id));
            pdfModes_->setCurrentIndex(qMax(0, pdfModes_->findData(prefs_.value("pdf_view_mode").toString())));
        }
        const int speed = qRound(prefs_.value("speed").toDouble(1.0) * 100);
        const int volume = qRound(prefs_.value("volume").toDouble(1.0) * 100);
        {
            QSignalBlocker speedBlock(speed_);
            QSignalBlocker volumeBlock(volume_);
            QSignalBlocker autoAdvanceBlock(autoAdvance_);
            speed_->setValue(speed);
            volume_->setValue(volume);
            autoAdvance_->setChecked(prefs_.value("auto_advance_sections").toBool(true));
        }
        findChild<QAction *>("AutoOcrAction")->setChecked(prefs_.value("auto_ocr_scanned_pdf").toBool());
        speedLabel_->setText(tr("%1×").arg(speed_->value() / 100.0, 0, 'f', 2));
        volumeLabel_->setText(tr("%1%").arg(volume_->value()));
        playback_.setVolume(volume_->value() / 100.0f);
        applyTheme();
        populateRecent(reply.value("recent").toArray());
        refreshControls();
        message(tr("Ready"));
        if (!initialPath.isEmpty())
            openDocument(initialPath);
    });
}

void MainWindow::setPreference(const QString &name, const QJsonValue &value)
{
    if (prefs_.value(name) == value)
        return;
    prefs_.insert(name, value);
    if (workerReady_) {
        worker_.request("preferences", {{name, value}});
        const auto state = playback_.state();
        if ((name == "speed" || name == voicePreference())
            && (state == Playback::State::Playing || state == Playback::State::Buffering))
            playActive();
    }
}

QString MainWindow::voicePreference() const
{
    return prefs_.value("speech_model").toObject().isEmpty() ? "voice" : "speech_model_voice";
}

void MainWindow::refreshSpeechControls()
{
    const auto backend = prefs_.value("speech_backend").toString();
    const auto model = prefs_.value("speech_model").toObject();
    const auto repo = model.value("repo").toString();
    const bool cached = model.isEmpty() ? defaultWeightsReady_ : selectedModelCached_;
    const auto tooltip = repo.isEmpty() ? tr("Bundled Phonon model")
        : tr("%1 · %2").arg(repo, model.value("device").toString().toUpper());
    ttsStatus_->setText(backend.isEmpty() ? (cached ? tr("Offline ready") : tr("Model not cached")) : tr("Speech server"));
    ttsStatus_->setToolTip(backend.isEmpty() ? tooltip : tooltip + '\n' + backend);
    restyle(ttsStatus_, "badge", backend.isEmpty() && !cached ? "warn" : "ok");
    modelButton_->setToolTip(tr("Change speech model or backend\n%1").arg(tooltip));

    QSignalBlocker voiceBlock(voices_);
    voices_->clear();
    if (model.isEmpty())
        voices_->addItem("Easton", "Easton");
    voices_->addItem(tr("Default"), "default");
    for (const auto &voice : model.value("voices").toArray()) {
        const auto name = voice.toString();
        if (!name.isEmpty() && voices_->findData(name) < 0)
            voices_->addItem(name, name);
    }
    const bool customSupported = model.isEmpty() || model.value("engine").toString() == "phonon";
    if (customSupported)
        voices_->addItem(tr("Custom…"), "custom");
    const auto voice = prefs_.value(voicePreference()).toString(model.isEmpty() ? "Easton" : "default");
    const bool customSelected = customSupported && voices_->findData(voice) < 0;
    voices_->setCurrentIndex(qMax(0, voices_->findData(customSelected ? "custom" : voice)));
    voices_->setEnabled(voices_->count() > 1);
    customVoice_->setVisible(customSelected);
    if (customSelected)
        customVoice_->setText(voice);
}

void MainWindow::chooseSpeechBackend()
{
    if (!workerReady_ || preparingModel_)
        return;
    QDialog dialog(this);
    dialog.setObjectName("SpeechSettingsDialog");
    dialog.setWindowTitle(tr("Speech Model and Backend"));
    auto *layout = new QFormLayout(&dialog);
    auto *backend = new QLineEdit(prefs_.value("speech_backend").toString());
    backend->setObjectName("SpeechBackendUrl");
    backend->setPlaceholderText("https://reader.example.ts.net");
    auto *repo = new QLineEdit(prefs_.value("speech_model").toObject().value("repo").toString());
    repo->setObjectName("SpeechModelRepo");
    repo->setPlaceholderText(tr("Model ID"));
    auto *browse = button(tr("List server models"));
    browse->setObjectName("SpeechModelBrowse");
    auto *modelRow = new QHBoxLayout;
    modelRow->addWidget(repo, 1);
    modelRow->addWidget(browse);
    layout->addRow(tr("Backend URL"), backend);
    layout->addRow(tr("Speech model"), modelRow);
    auto *hint = label(tr("Enter a Hugging Face model ID for local speech or list the models on your server. "
                          "Selecting a server model downloads it if needed."), "muted");
    hint->setWordWrap(true);
    layout->addRow(hint);
    auto *models = new QListWidget;
    models->setObjectName("SpeechModelList");
    models->setAccessibleName(tr("Server models"));
    models->setWordWrap(true);
    models->setTextElideMode(Qt::ElideNone);
    models->setResizeMode(QListView::Adjust);
    models->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    models->setVerticalScrollMode(QAbstractItemView::ScrollPerPixel);
    models->setItemDelegate(new ModelNameDelegate(models));
    models->setMinimumHeight(260);
    models->hide();
    layout->addRow(models);
    browse->setEnabled(!backend->text().trimmed().isEmpty());
    connect(backend, &QLineEdit::textChanged, &dialog, [browse, models](const QString &url) {
        models->clear();
        models->hide();
        browse->setEnabled(!url.trimmed().isEmpty());
    });
    connect(browse, &QPushButton::clicked, &dialog, [this, backend, models, browse, guard = QPointer(&dialog)] {
        const auto url = backend->text().trimmed();
        browse->setEnabled(false);
        worker_.request("list_speech_models", {{"backend", url}},
                        [guard, backend, models, browse, url](const QJsonObject &reply, const QString &error) {
            if (!guard || backend->text().trimmed() != url)
                return;
            browse->setEnabled(true);
            const auto entries = reply.value("models").toArray();
            if (!error.isEmpty() || entries.isEmpty()) {
                QMessageBox::information(guard, tr("Server Models"),
                    error.isEmpty() ? tr("The server has no offline text-to-speech models.") : error);
                return;
            }
            models->clear();
            for (const auto &entry : entries) {
                const auto model = entry.toObject();
                const auto name = model.value("name").toString();
                const auto title = model.value("installed").toBool() ? name : tr("%1 · Download").arg(name);
                auto *item = new QListWidgetItem(title, models);
                item->setData(Qt::UserRole, model.value("id").toString());
            }
            models->show();
            guard->resize(qMax(guard->width(), 640), guard->sizeHint().height());
            models->setFocus();
        });
    });
    const auto selectModel = [repo, &dialog](QListWidgetItem *item) {
        if (!dialog.isVisible())
            return;
        repo->setText(item->data(Qt::UserRole).toString());
        dialog.accept();
    };
    connect(models, &QListWidget::itemClicked, &dialog, selectModel);
    connect(models, &QListWidget::itemActivated, &dialog, selectModel);
    auto *buttons = new QDialogButtonBox(QDialogButtonBox::Ok | QDialogButtonBox::Cancel);
    connect(buttons, &QDialogButtonBox::accepted, &dialog, &QDialog::accept);
    connect(buttons, &QDialogButtonBox::rejected, &dialog, &QDialog::reject);
    layout->addRow(buttons);
    dialog.setMinimumWidth(460);
    repo->setFocus();
    if (dialog.exec() != QDialog::Accepted)
        return;

    preparingModel_ = true;
    refreshControls();
    message(tr("Preparing speech model…"));
    auto *progress = new QProgressDialog(tr("Preparing speech model…"), {}, 0, 0, this);
    progress->setObjectName("SpeechModelProgress");
    progress->setWindowTitle(tr("Speech Model"));
    progress->setCancelButton(nullptr);
    progress->setAutoClose(false);
    progress->setAutoReset(false);
    progress->setMinimumDuration(0);
    progress->setMinimumWidth(380);
    progress->show();
    const QPointer progressGuard(progress);
    const int request = worker_.request("configure_speech", {{"backend", backend->text()}, {"repo", repo->text()}},
                    [this, progressGuard](const QJsonObject &reply, const QString &error) {
        if (progressGuard) {
            progressGuard->hide();
            progressGuard->deleteLater();
        }
        preparingModel_ = false;
        refreshControls();
        if (!error.isEmpty()) {
            message(error);
            QMessageBox::warning(this, tr("Could Not Load Speech Model"), error);
            return;
        }
        const auto settings = reply.value("preferences").toObject();
        for (auto setting = settings.begin(); setting != settings.end(); ++setting)
            prefs_.insert(setting.key(), setting.value());
        defaultWeightsReady_ = reply.value("weights_ready").toBool(defaultWeightsReady_);
        selectedModelCached_ = true;
        refreshSpeechControls();
        const auto model = settings.value("speech_model").toObject();
        message(model.isEmpty() ? tr("Using the default local model")
                                : tr("Using %1 on %2").arg(model.value("repo").toString(), model.value("device").toString().toUpper()));
        const auto state = playback_.state();
        if (state == Playback::State::Playing || state == Playback::State::Buffering)
            playActive();
        else if (state == Playback::State::Paused)
            playback_.stop();
    });
    connect(&worker_, &Worker::modelProgress, progress, [progress, request](int id, const QString &phase, int percent) {
        if (id != request)
            return;
        progress->setLabelText(phase == "downloading" ? tr("Downloading model on the server…")
                                                      : tr("Loading speech model…"));
        progress->setRange(0, percent < 0 ? 0 : 100);
        if (percent >= 0)
            progress->setValue(percent);
    });
}

void MainWindow::applyTheme()
{
    theme_ = &Theme::get(prefs_.value("theme").toString());
    setStyleSheet(theme_->stylesheet());
    const int size = std::clamp(prefs_.value("font_size").toInt(16), 11, 32);
    fontSize_->setText(tr("%1 pt").arg(size));
    if (!sections_.isEmpty()) {
        reader_->setSection(section(), *theme_, size);
        reader_->highlight(chunkIndex_);
    }
}

void MainWindow::refreshControls()
{
    const bool ready = workerReady_ && !opening_;
    const bool loaded = ready && !sections_.isEmpty();
    openButton_->setEnabled(ready);
    welcomeOpen_->setEnabled(ready);
    modelButton_->setEnabled(workerReady_ && !preparingModel_);
    modelButton_->setText(preparingModel_ ? tr("Loading…") : tr("Model…"));
    play_->setEnabled(loaded);
    ocr_->setEnabled(loaded && ocrAvailable_ && !recognizing_);
    export_->setEnabled(loaded && exportId_ == 0 && !chunks(sectionIndex_).isEmpty());
}

void MainWindow::message(const QString &text)
{
    status_->setText(text);
    status_->setToolTip(text);
}

void MainWindow::chooseDocument()
{
    if (!workerReady_ || opening_)
        return;
    const QString path = QFileDialog::getOpenFileName(
        this, tr("Open EPUB or PDF"), QDir::homePath(), tr("Books and documents (*.epub *.pdf)"));
    if (!path.isEmpty())
        openDocument(path);
}

void MainWindow::openDocument(const QString &path)
{
    if (!workerReady_ || path.isEmpty())
        return;
    stop();
    opening_ = true;
    refreshControls();
    const int revision = ++openRevision_;
    message(tr("Opening %1…").arg(QFileInfo(path).fileName()));
    worker_.request("open", {{"path", path}, {"document", revision}},
                    [this, revision](const QJsonObject &reply, const QString &error) {
        if (revision != openRevision_)
            return;
        opening_ = false;
        if (!error.isEmpty()) {
            message(error);
            refreshControls();
            return;
        }
        documentId_ = revision;
        recognizing_ = false;
        ++renderRevision_;
        ++searchRevision_;
        pdfPixmap_ = {};
        document_ = reply;
        sections_ = document_.take("sections").toArray();
        populateDocument();
        refreshControls();
        if (!recognizing_)
            message(tr("Opened %1").arg(document_.value("title").toString()));
    });
}

void MainWindow::populateDocument()
{
    const auto title = document_.value("title").toString();
    setWindowTitle(tr("%1 — Phonon Reader").arg(title));
    documentTitle_->setText(title);
    documentAuthor_->setText(document_.value("author").toString());
    const auto format = document_.value("format").toString().toUpper();
    documentDetails_->setText(isPdf() ? tr("%1 · %n page(s)", nullptr, sections_.size()).arg(format)
                                      : tr("%1 · %n chapter(s)", nullptr, sections_.size()).arg(format));
    QPixmap cover;
    cover.loadFromData(decoded(document_.value("cover")));
    if (cover.isNull()) {
        cover_->setPixmap({});
        cover_->setText(format);
    } else {
        cover_->setText({});
        cover_->setPixmap(cover.scaled(cover_->size(), Qt::KeepAspectRatio, Qt::SmoothTransformation));
    }

    toc_->clear();
    populateToc(toc_->invisibleRootItem(), document_.value("toc").toArray());
    toc_->expandToDepth(0);
    const auto entry = document_.value("entry").toObject();
    populateBookmarks(entry.value("bookmarks").toArray());
    populateRecent(document_.value("recent").toArray());
    searchText_->clear();
    searchCount_->clear();
    results_->clear();
    center_->setCurrentIndex(1);
    if (!sections_.isEmpty()) {
        const int target = entry.value("last_section_index").toInt();
        const int chunk = entry.value("last_chunk_index").toInt();
        showSection(target, chunk, chunk > 0);
    }
}

void MainWindow::populateToc(QTreeWidgetItem *parent, const QJsonArray &entries)
{
    for (const auto &value : entries) {
        const auto entry = value.toObject();
        auto *item = new QTreeWidgetItem(parent, {entry.value("title").toString()});
        item->setData(0, Qt::UserRole, entry.value("section_index").toInt());
        populateToc(item, entry.value("children").toArray());
    }
}

void MainWindow::populateRecent(const QJsonArray &entries)
{
    for (auto *list : {recent_, welcomeRecent_}) {
        list->clear();
        for (const auto &value : entries) {
            const auto entry = value.toObject();
            auto *item = new QListWidgetItem(entry.value("title").toString(), list);
            const auto path = entry.value("file_path").toString();
            item->setData(Qt::UserRole, path);
            item->setToolTip(path);
        }
    }
}

void MainWindow::populateBookmarks(const QJsonArray &entries)
{
    bookmarks_->clear();
    for (const auto &value : entries) {
        const auto entry = value.toObject();
        auto *item = new QListWidgetItem(entry.value("label").toString(), bookmarks_);
        item->setData(Qt::UserRole, entry.value("section_index").toInt());
        item->setData(Qt::UserRole + 1, entry.value("chunk_index").toInt());
    }
}

QJsonObject MainWindow::section() const
{
    return sections_.at(sectionIndex_).toObject();
}

QJsonArray MainWindow::chunks(int index) const
{
    return sections_.at(index).toObject().value("chunks").toArray();
}

bool MainWindow::isPdf() const
{
    return document_.value("format").toString() == "pdf";
}

QString MainWindow::titleAt(int index) const
{
    return sections_.at(index).toObject().value("title").toString();
}

void MainWindow::showSection(int sectionNumber, int chunk, bool highlight)
{
    if (sections_.isEmpty())
        return;
    sectionIndex_ = std::clamp(sectionNumber, 0, int(sections_.size()) - 1);
    chunkIndex_ = std::clamp(chunk, 0, qMax(0, int(chunks(sectionIndex_).size()) - 1));
    const auto current = section();
    sectionTitle_->setText(titleAt(sectionIndex_));
    sectionProgress_->setText(isPdf() ? tr("Page %1 of %2").arg(sectionIndex_ + 1).arg(sections_.size())
                                     : tr("Chapter %1 of %2").arg(sectionIndex_ + 1).arg(sections_.size()));
    restyle(ocr_, "needsOcr", current.value("needs_ocr").toBool() ? "true" : "false");
    for (QTreeWidgetItemIterator item(toc_); *item; ++item) {
        if ((*item)->data(0, Qt::UserRole).toInt() == sectionIndex_) {
            toc_->setCurrentItem(*item);
            toc_->scrollToItem(*item);
            break;
        }
    }

    reader_->setSection(current, *theme_, std::clamp(prefs_.value("font_size").toInt(16), 11, 32));
    queue_->clear();
    for (const auto &value : chunks(sectionIndex_)) {
        const auto text = value.toObject().value("text").toString();
        auto *item = new QListWidgetItem(text.size() > 145 ? text.left(142) + QStringLiteral("…") : text, queue_);
        item->setToolTip(text);
    }
    updateReadingPosition(highlight);
    pdfPixmap_ = {};
    updatePdfMode();
    refreshControls();
    if (isPdf() && prefs_.value("auto_ocr_scanned_pdf").toBool() && current.value("needs_ocr").toBool()
        && !current.value("ocr_applied").toBool() && !recognizing_ && ocrAvailable_)
        runOcr();
}

void MainWindow::updateReadingPosition(bool highlight)
{
    const int count = queue_->count();
    queue_->setCurrentRow(count ? chunkIndex_ : -1);
    if (auto *item = queue_->currentItem())
        queue_->scrollToItem(item);
    queueCount_->setText(tr("%1 / %2").arg(count ? chunkIndex_ + 1 : 0).arg(count));
    reader_->highlight(highlight && count ? chunkIndex_ : -1);
}

void MainWindow::navigate(int sectionNumber, int chunk, bool highlight)
{
    if (opening_ || sections_.isEmpty())
        return;
    stop();
    if (sectionNumber == sectionIndex_) {
        chunkIndex_ = std::clamp(chunk, 0, qMax(0, int(chunks(sectionIndex_).size()) - 1));
        updateReadingPosition(highlight);
    } else {
        showSection(sectionNumber, chunk, highlight);
    }
    updatePosition();
}

void MainWindow::updatePosition()
{
    if (!sections_.isEmpty()) {
        worker_.request("position", {
            {"path", document_.value("path")}, {"section", sectionIndex_}, {"chunk", chunkIndex_},
        });
    }
}

void MainWindow::search()
{
    if (opening_ || sections_.isEmpty())
        return;
    results_->clear();
    const auto query = searchText_->text().trimmed();
    const int revision = ++searchRevision_;
    if (query.isEmpty()) {
        searchCount_->clear();
        return;
    }
    const int id = documentId_;
    worker_.request("search", {{"document", id}, {"query", query}},
                    [this, id, revision](const QJsonObject &reply, const QString &error) {
        if (id != documentId_ || revision != searchRevision_)
            return;
        if (!error.isEmpty()) {
            message(error);
            return;
        }
        const auto hits = reply.value("hits").toArray();
        searchCount_->setText(tr("%n match(es)", nullptr, hits.size()));
        for (const auto &value : hits) {
            const auto hit = value.toObject();
            auto *item = new QListWidgetItem(hit.value("section_title").toString() + '\n'
                                             + hit.value("snippet").toString(), results_);
            item->setData(Qt::UserRole, hit.value("section_index").toInt());
            item->setData(Qt::UserRole + 1, hit.value("chunk_index").toInt());
        }
    });
}

void MainWindow::addBookmark(int chunk)
{
    if (opening_ || sections_.isEmpty())
        return;
    const int id = documentId_;
    const auto text = chunks(sectionIndex_).at(chunk).toObject().value("text").toString();
    auto title = titleAt(sectionIndex_);
    if (!text.isEmpty())
        title += QStringLiteral(" — ") + text.left(52);
    worker_.request("bookmark", {{"document", id}, {"section", sectionIndex_}, {"chunk", chunk}, {"label", title}},
                    [this, id](const QJsonObject &reply, const QString &error) {
        if (id != documentId_)
            return;
        if (error.isEmpty()) {
            populateBookmarks(reply.value("bookmarks").toArray());
            message(tr("Passage bookmarked"));
        } else {
            message(error);
        }
    });
}

void MainWindow::removeBookmark(int sectionNumber, int chunk)
{
    if (opening_)
        return;
    const int id = documentId_;
    worker_.request("remove_bookmark", {{"document", id}, {"section", sectionNumber}, {"chunk", chunk}},
                    [this, id](const QJsonObject &reply, const QString &error) {
        if (id != documentId_)
            return;
        if (error.isEmpty())
            populateBookmarks(reply.value("bookmarks").toArray());
        else
            message(error);
    });
}

void MainWindow::exportSection()
{
    const auto current = chunks(sectionIndex_);
    if (opening_ || current.isEmpty() || exportId_ != 0)
        return;
    auto title = titleAt(sectionIndex_);
    title.replace('/', '_');
    const auto path = QFileDialog::getSaveFileName(
        this, tr("Export Chapter or Page Audio"), QDir::home().filePath(title + ".wav"), tr("WAV Audio (*.wav)"));
    if (path.isEmpty())
        return;
    QJsonArray texts;
    for (const auto &value : current)
        texts.append(value.toObject().value("text"));
    auto request = speechRequest({});
    request.remove("text");
    request.insert("path", path);
    request.insert("texts", texts);
    message(tr("Exporting WAV…"));
    exportId_ = worker_.request("export", request, [this](const QJsonObject &reply, const QString &error) {
        exportId_ = 0;
        refreshControls();
        message(error.isEmpty() ? tr("Exported %1").arg(QFileInfo(reply.value("path").toString()).fileName()) : error);
    });
    refreshControls();
}

void MainWindow::updatePdfMode()
{
    const auto mode = prefs_.value("pdf_view_mode").toString("split");
    const bool showPage = isPdf() && mode != "text";
    pdfModes_->setVisible(isPdf());
    pdfPanel_->setVisible(showPage);
    reader_->setVisible(!isPdf() || mode != "page");
    if (showPage && pdfPixmap_.isNull())
        loadPdfPage();
}

void MainWindow::loadPdfPage()
{
    const int id = documentId_;
    const int page = sectionIndex_;
    const int revision = ++renderRevision_;
    const double scale = std::clamp(zoom_ * devicePixelRatioF(), 2.0, 4.0);
    if (pdfPixmap_.isNull()) {
        pdfImage_->setPixmap({});
        pdfImage_->setText(tr("Rendering page %1…").arg(page + 1));
        pdfImage_->adjustSize();
    }
    worker_.request("render", {{"document", id}, {"section", page}, {"scale", scale}},
                    [this, id, page, scale, revision](const QJsonObject &reply, const QString &error) {
        if (id != documentId_ || page != sectionIndex_ || revision != renderRevision_)
            return;
        if (!error.isEmpty() || !pdfPixmap_.loadFromData(decoded(reply.value("image")))) {
            pdfImage_->setText(error.isEmpty() ? tr("Unable to render page.") : error);
            pdfImage_->adjustSize();
            return;
        }
        pixmapScale_ = scale;
        resizePdfPage();
    });
}

void MainWindow::resizePdfPage()
{
    if (pdfPixmap_.isNull())
        return;
    const double baseWidth = pdfPixmap_.width() / pixmapScale_;
    const int width = fitWidth_ ? qMax(100, pdfScroll_->viewport()->width() - 18)
                               : qRound(baseWidth * zoom_);
    const double pixelRatio = devicePixelRatioF();
    auto scaled = pdfPixmap_.scaledToWidth(qRound(width * pixelRatio), Qt::SmoothTransformation);
    scaled.setDevicePixelRatio(pixelRatio);
    pdfImage_->setPixmap(scaled);
    pdfImage_->resize(scaled.deviceIndependentSize().toSize());
    pdfZoom_->setText(tr("%1%").arg(qRound(width * 100 / baseWidth)));
}

void MainWindow::runOcr()
{
    if (opening_ || recognizing_ || sections_.isEmpty() || !ocrAvailable_)
        return;
    const int id = documentId_;
    const int index = sectionIndex_;
    recognizing_ = true;
    refreshControls();
    message(tr("Running offline OCR…"));
    worker_.request("ocr", {{"document", id}, {"section", index}},
                    [this, id, index](const QJsonObject &reply, const QString &error) {
        if (id != documentId_)
            return;
        recognizing_ = false;
        refreshControls();
        if (!error.isEmpty()) {
            message(error);
            return;
        }
        const auto updated = reply.value("section").toObject();
        sections_.replace(index, updated);
        if (index == sectionIndex_) {
            stop();
            showSection(index, chunkIndex_);
        }
        int recognized = 0;
        for (const auto &chunk : updated.value("chunks").toArray())
            recognized += chunk.toObject().value("is_ocr").toBool();
        message(recognized ? tr("OCR recognized %n sentence(s)", nullptr, recognized)
                           : tr("OCR found no readable text"));
    });
}

QJsonObject MainWindow::speechRequest(const QString &text) const
{
    auto language = document_.value("language").toString("en").toLower();
    language.replace('_', '-');
    const auto voiceKey = voicePreference();
    return {{"text", text}, {"voice", prefs_.value(voiceKey).toString(voiceKey == "voice" ? "Easton" : "default")},
            {"lang", language.section('-', 0, 0)}, {"speed", prefs_.value("speed").toDouble(1.0)},
            {"backend", prefs_.value("speech_backend").toString()}, {"model", prefs_.value("speech_model").toObject()}};
}

void MainWindow::stop()
{
    ++speechRevision_;
    selection_.clear();
    playback_.stop();
    reader_->highlight(-1);
    if (!sections_.isEmpty())
        message(tr("Stopped"));
}

void MainWindow::playPause()
{
    if (opening_ || sections_.isEmpty())
        return;
    if (playback_.state() == Playback::State::Idle)
        readFrom(chunkIndex_);
    else
        playback_.toggle();
}

void MainWindow::readFrom(int chunk)
{
    if (!workerReady_ || opening_ || sections_.isEmpty())
        return;
    if (chunks(sectionIndex_).isEmpty()) {
        message(section().value("needs_ocr").toBool() ? tr("Run offline OCR to read this page.")
                                                    : tr("There is no readable text in this section."));
        return;
    }
    selection_.clear();
    ++speechRevision_;
    chunkIndex_ = std::clamp(chunk, 0, int(chunks(sectionIndex_).size()) - 1);
    playActive();
}

void MainWindow::readSelection(const QString &text)
{
    if (opening_ || sections_.isEmpty())
        return;
    if (text.isEmpty()) {
        message(tr("Select text in the reader first."));
        return;
    }
    stop();
    const int revision = speechRevision_;
    worker_.request("chunk_selection", {{"text", text}}, [this, revision](const QJsonObject &reply, const QString &error) {
        if (revision != speechRevision_)
            return;
        if (!error.isEmpty()) {
            message(error);
            return;
        }
        for (const auto &value : reply.value("texts").toArray())
            selection_.append(value.toString());
        selectionIndex_ = 0;
        if (selection_.isEmpty())
            message(tr("There is no readable text in this selection."));
        else
            playActive();
    });
}

void MainWindow::playActive()
{
    if (!selection_.isEmpty()) {
        playback_.play(speechRequest(selection_.at(selectionIndex_)));
        if (selectionIndex_ + 1 < selection_.size())
            playback_.prefetch(speechRequest(selection_.at(selectionIndex_ + 1)));
        return;
    }
    const auto items = chunks(sectionIndex_);
    if (items.isEmpty())
        return;
    updateReadingPosition(true);
    updatePosition();
    playback_.play(speechRequest(items.at(chunkIndex_).toObject().value("text").toString()));
    const auto next = nextSentence(1, prefs_.value("auto_advance_sections").toBool());
    if (next.first >= 0)
        playback_.prefetch(speechRequest(chunks(next.first).at(next.second).toObject().value("text").toString()));
}

QPair<int, int> MainWindow::nextSentence(int delta, bool crossSection) const
{
    const int target = chunkIndex_ + delta;
    const auto current = chunks(sectionIndex_);
    if (target >= 0 && target < current.size())
        return {sectionIndex_, target};
    if (crossSection) {
        for (int index = sectionIndex_ + delta; index >= 0 && index < sections_.size(); index += delta) {
            const int count = chunks(index).size();
            if (count)
                return {index, delta > 0 ? 0 : count - 1};
        }
    }
    return {-1, -1};
}

void MainWindow::shiftSentence(int delta)
{
    if (opening_ || sections_.isEmpty())
        return;
    if (!selection_.isEmpty()) {
        selectionIndex_ = std::clamp(selectionIndex_ + delta, 0, int(selection_.size()) - 1);
        playActive();
        return;
    }
    const auto next = nextSentence(delta, true);
    if (next.first >= 0) {
        if (next.first != sectionIndex_)
            showSection(next.first, next.second);
        readFrom(next.second);
    }
}

void MainWindow::shiftSection(int delta)
{
    const int next = sectionIndex_ + delta;
    if (opening_ || next < 0 || next >= sections_.size())
        return;
    const auto state = playback_.state();
    const bool playing = state == Playback::State::Playing || state == Playback::State::Buffering;
    navigate(next);
    if (playing)
        readFrom(0);
}

void MainWindow::onPlaybackFinished()
{
    if (!selection_.isEmpty()) {
        if (++selectionIndex_ < selection_.size())
            playActive();
        else {
            selection_.clear();
            message(tr("Finished selection"));
        }
        return;
    }
    const auto next = nextSentence(1, prefs_.value("auto_advance_sections").toBool());
    if (next.first < 0) {
        message(tr("Finished narration"));
        return;
    }
    if (next.first != sectionIndex_)
        showSection(next.first, next.second);
    chunkIndex_ = next.second;
    playActive();
}

bool MainWindow::eventFilter(QObject *object, QEvent *event)
{
    if (event->type() == QEvent::Resize && object == pdfScroll_->viewport() && fitWidth_)
        resizePdfPage();
    if (event->type() == QEvent::KeyPress && !sections_.isEmpty()) {
        const auto *key = static_cast<QKeyEvent *>(event);
        auto *focus = QApplication::focusWidget();
        if (key->key() == Qt::Key_Space && !key->modifiers() && focus && focus->window() == this
            && !qobject_cast<QLineEdit *>(focus)) {
            if (!key->isAutoRepeat())
                playPause();
            return true;
        }
    }
    return QMainWindow::eventFilter(object, event);
}

void MainWindow::dragEnterEvent(QDragEnterEvent *event)
{
    const auto urls = event->mimeData()->urls();
    if (std::any_of(urls.begin(), urls.end(), supported))
        event->acceptProposedAction();
}

void MainWindow::dropEvent(QDropEvent *event)
{
    for (const auto &url : event->mimeData()->urls()) {
        if (supported(url)) {
            event->acceptProposedAction();
            openDocument(url.toLocalFile());
            return;
        }
    }
}
