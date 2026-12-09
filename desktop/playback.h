#pragma once

#include <QAudioOutput>
#include <QJsonObject>
#include <QMediaPlayer>
#include <QSet>
#include <QTemporaryFile>
#include <memory>

class Worker;

class Playback final : public QObject {
    Q_OBJECT

public:
    enum class State { Idle, Buffering, Playing, Paused };
    explicit Playback(Worker &worker, QObject *parent = nullptr);
    ~Playback() override;
    void play(const QJsonObject &speech);
    void prefetch(const QJsonObject &speech);
    void toggle();
    void stop();
    void setVolume(float volume);
    State state() const { return state_; }

signals:
    void stateChanged();
    void finished();
    void failed(const QString &message);

private:
    void fetch(const QJsonObject &speech);
    void startAudio(const QByteArray &wav);
    void clearPlayer();
    void setState(State state);

    Worker &worker_;
    QAudioOutput output_;
    QMediaPlayer player_;
    std::unique_ptr<QTemporaryFile> file_;
    QByteArray active_;
    QJsonObject currentSpeech_;
    QHash<QByteArray, QByteArray> cache_;
    QSet<QByteArray> inFlight_;
    State state_ = State::Idle;
};
