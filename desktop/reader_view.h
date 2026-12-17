#pragma once

#include <QJsonObject>
#include <QTextEdit>
#include <optional>

#include "theme.h"

class ReaderView final : public QTextEdit {
    Q_OBJECT

public:
    explicit ReaderView(QWidget *parent = nullptr);

    void setSection(const QJsonObject &section, const Theme &theme, int fontSize);
    void highlight(int chunk, bool scroll = true);
    QString selectionText() const;

signals:
    void readFrom(int chunk);
    void readSelection(const QString &text);
    void bookmark(int chunk);

protected:
    void mousePressEvent(QMouseEvent *event) override;
    void mouseMoveEvent(QMouseEvent *event) override;
    void mouseReleaseEvent(QMouseEvent *event) override;
    void contextMenuEvent(QContextMenuEvent *event) override;

private:
    int chunkAt(const QPointF &viewportPos) const;

    struct Range { int start, end, chunk; };
    QList<Range> ranges_;
    std::optional<QPointF> clickOrigin_;
    const Theme *theme_ = &Theme::get("light");
};
