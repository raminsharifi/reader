#pragma once

#include <QColor>
#include <QHash>
#include <QString>

struct Theme {
    QString id;
    QString label;
    QHash<QString, QString> colors;

    QColor color(const QString &role) const;
    QString stylesheet() const;

    static const Theme &get(const QString &id);
};
