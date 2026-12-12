#include "playback.h"

#include "worker.h"

#include <QJsonDocument>
#include <QUrl>

namespace {
QByteArray speechKey(const QJsonObject &speech)
{
    return QJsonDocument(speech).toJson(QJsonDocument::Compact);
}
}

Playback::Playback(Worker &worker, QObject *parent) : QObject(parent), worker_(worker)
{
    player_.setAudioOutput(&output_);
#if QT_VERSION >= QT_VERSION_CHECK(6, 10, 0)
    using Pitch = QMediaPlayer::PitchCompensationAvailability;
    const auto support = player_.pitchCompensationAvailability();
    if (support == Pitch::Available)
        player_.setPitchCompensation(true);
    liveRate_ = support == Pitch::AlwaysOn || (support == Pitch::Available && player_.pitchCompensation());
#endif
    connect(&player_, &QMediaPlayer::mediaStatusChanged, this, [this](QMediaPlayer::MediaStatus state) {
        if (state == QMediaPlayer::EndOfMedia && state_ == State::Playing) {
            stop();
            emit finished();
        }
    });
    connect(&player_, &QMediaPlayer::errorOccurred, this, [this](QMediaPlayer::Error error, const QString &message) {
        if (error != QMediaPlayer::NoError && state_ != State::Idle) {
            stop();
            emit failed(message);
        }
    });
}

Playback::~Playback()
{
    player_.disconnect(this);
    clearPlayer();
}

void Playback::setRate(double rate)
{
    if (liveRate_)
        player_.setPlaybackRate(qBound(0.5, rate, 2.0));
}

void Playback::setVolume(float volume)
{
    output_.setVolume(volume);
}

void Playback::setState(State state)
{
    if (state == state_)
        return;
    state_ = state;
    emit stateChanged();
}

void Playback::clearPlayer()
{
    player_.stop();
    player_.setSource(QUrl());
    audio_.close();
    audio_.setData({});
}

void Playback::stop()
{
    active_.clear();
    currentSpeech_ = {};
    setState(State::Idle);
    clearPlayer();
}

void Playback::play(const QJsonObject &speech)
{
    stop();
    currentSpeech_ = speech;
    active_ = speechKey(speech);
    if (cache_.contains(active_)) {
        startAudio(cache_.value(active_));
    } else {
        setState(State::Buffering);
        fetch(speech);
    }
}

void Playback::prefetch(const QJsonObject &speech)
{
    fetch(speech);
}

void Playback::fetch(const QJsonObject &speech)
{
    const auto key = speechKey(speech);
    if (inFlight_.size() >= 2 || cache_.contains(key) || inFlight_.contains(key))
        return;
    inFlight_.insert(key);
    worker_.request("synthesize", speech, [this, key](const QJsonObject &reply, const QString &error) {
        inFlight_.remove(key);
        if (!error.isEmpty()) {
            if (key == active_) {
                stop();
                emit failed(error);
            }
        } else {
            const auto wav = QByteArray::fromBase64(reply.value("wav").toString().toLatin1());
            if (cache_.size() >= 20) {
                auto discard = cache_.begin();
                if (discard.key() == active_)
                    ++discard;
                cache_.erase(discard);
            }
            cache_.insert(key, wav);
            if (key == active_ && state_ == State::Buffering)
                startAudio(wav);
        }
        if (!currentSpeech_.isEmpty() && (state_ == State::Buffering || state_ == State::Paused))
            fetch(currentSpeech_);
    });
}

void Playback::startAudio(const QByteArray &wav)
{
    // QBuffer retains the shared QByteArray until the player is detached.
    audio_.setData(wav);
    if (wav.isEmpty() || !audio_.open(QIODevice::ReadOnly)) {
        stop();
        emit failed(tr("Could not prepare the audio for playback."));
        return;
    }
    setState(State::Playing);
    player_.setSourceDevice(&audio_, QUrl("memory:/sentence.wav"));
    if (state_ == State::Playing)
        player_.play();
}

void Playback::toggle()
{
    if (state_ == State::Playing || state_ == State::Buffering) {
        setState(State::Paused);
        if (audio_.isOpen())
            player_.pause();
    } else if (state_ == State::Paused) {
        if (audio_.isOpen()) {
            setState(State::Playing);
            player_.play();
        } else if (cache_.contains(active_)) {
            startAudio(cache_.value(active_));
        } else {
            setState(State::Buffering);
            fetch(currentSpeech_);
        }
    }
}
