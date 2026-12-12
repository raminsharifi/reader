#pragma once

#include <QHash>
#include <QJsonObject>
#include <QProcess>
#include <functional>

class Worker final : public QObject {
    Q_OBJECT

public:
    using Reply = std::function<void(const QJsonObject &, const QString &)>;
    explicit Worker(QObject *parent = nullptr);
    ~Worker() override;

    int request(const QString &op, QJsonObject args = {}, Reply reply = {});
    void start();

signals:
    void progress(int id, int done, int total);
    void modelProgress(int id, const QString &phase, int percent);
    void failed(const QString &message);

private:
    void readMessages();
    void fail(const QString &message);

    QProcess process_;
    QByteArray outgoing_;
    QByteArray input_;
    qsizetype scanned_ = 0;
    QString failure_;
    QHash<int, Reply> pending_;
    int nextId_ = 0;
    bool closing_ = false;
};
