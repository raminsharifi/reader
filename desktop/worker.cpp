#include "worker.h"

#include <QDir>
#include <QJsonArray>
#include <QJsonDocument>
#include <QProcessEnvironment>
#include <QTimer>
#include <utility>

Worker::Worker(QObject *parent) : QObject(parent)
{
    connect(&process_, &QProcess::started, this, [this] {
        process_.write(std::exchange(outgoing_, {}));
    });
    connect(&process_, &QProcess::readyReadStandardOutput, this, &Worker::readMessages);
    connect(&process_, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart)
            fail(tr("Could not start the reader backend. Run ./setup.sh first."));
    });
    connect(&process_, &QProcess::finished, this, [this] {
        readMessages();
        if (!closing_)
            fail(tr("The reader backend exited. Restart the reader to reconnect."));
    });
    process_.setProcessChannelMode(QProcess::ForwardedErrorChannel);
}

Worker::~Worker()
{
    closing_ = true;
    process_.disconnect(this);
    process_.closeWriteChannel();
    if (process_.state() != QProcess::NotRunning && !process_.waitForFinished(400)) {
        process_.kill();
        process_.waitForFinished();
    }
}

void Worker::start()
{
    const QDir backend(qEnvironmentVariable("PHONON_BACKEND_DIR", QStringLiteral(PHONON_BACKEND_DIR)));
    process_.setWorkingDirectory(backend.absolutePath());
    process_.setProgram(qEnvironmentVariable("PHONON_BACKEND_PYTHON",
                                             backend.filePath(".venv/bin/python")));
    process_.setArguments({"-u", "-m", "desktop_reader.worker"});
    process_.start();
}

int Worker::request(const QString &op, QJsonObject args, Reply reply)
{
    const int id = ++nextId_;
    if (!failure_.isEmpty()) {
        if (reply)
            QTimer::singleShot(0, this, [reply = std::move(reply), error = failure_] { reply({}, error); });
        return id;
    }
    if (reply)
        pending_.insert(id, std::move(reply));
    const auto record = QJsonDocument(QJsonObject{{"id", id}, {"op", op}, {"args", args}})
                            .toJson(QJsonDocument::Compact) + '\n';
    if (process_.state() == QProcess::Running)
        process_.write(record);
    else
        outgoing_ += record;
    return id;
}

void Worker::readMessages()
{
    input_ += process_.readAllStandardOutput();
    // Large document replies span many pipe reads. Search only new bytes.
    for (qsizetype end; (end = input_.indexOf('\n', scanned_)) >= 0;) {
        const auto message = QJsonDocument::fromJson(QByteArray::fromRawData(input_.constData(), end)).object();
        // Consume before invoking a callback that might run a modal event loop.
        input_.remove(0, end + 1);
        scanned_ = 0;
        const int id = message.value("id").toInt();
        const auto report = message.value("progress").toArray();
        const auto model = message.value("model_progress").toObject();
        if (report.size() == 2) {
            emit progress(id, report[0].toInt(), report[1].toInt());
        } else if (!model.isEmpty()) {
            emit modelProgress(id, model.value("phase").toString(), model.value("percent").toInt(-1));
        } else if (auto reply = pending_.take(id)) {
            reply(message.value("result").toObject(), message.value("error").toString());
        }
    }
    scanned_ = input_.size();
}

void Worker::fail(const QString &message)
{
    failure_ = message;
    auto callbacks = std::exchange(pending_, {});
    outgoing_.clear();
    for (const auto &reply : std::as_const(callbacks))
        reply({}, message);
    emit failed(message);
}
