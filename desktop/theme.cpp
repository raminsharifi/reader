#include "theme.h"

#include <QFile>

namespace {
const Theme themes[] = {
    {"dark", "Obsidian Dark", {
        {"bg", "#0E1617"},
        {"surface", "#172223"},
        {"surface_alt", "#223031"},
        {"border", "#354446"},
        {"text", "#F8FAFC"},
        {"text_muted", "#A8B9BB"},
        {"accent", "#85E5CA"},
        {"primary", "#85E5CA"},
        {"progress", "#85E5CA"},
        {"accent_hover", "#A7F6DC"},
        {"accent_fg", "#0E1617"},
        {"playback_accent", "#85E5CA"},
        {"highlight_bg", "#224840"},
        {"highlight_fg", "#F8FAFC"},
        {"reader_bg", "#0E1617"},
        {"reader_fg", "#F8FAFC"},
        {"badge_ok_bg", "#204039"},
        {"badge_ok_fg", "#A7F6DC"},
        {"badge_warn_bg", "#3C2A12"},
        {"badge_warn_fg", "#FCD34D"}
    }},
    {"light", "Warm Editorial", {
        {"bg", "#FAF6F0"},
        {"surface", "#E8D8C8"},
        {"surface_alt", "#F3E9DE"},
        {"border", "#C4AC9C"},
        {"text", "#282321"},
        {"text_muted", "#58453D"},
        {"accent", "#785040"},
        {"primary", "#805747"},
        {"progress", "#C17C60"},
        {"accent_hover", "#694234"},
        {"accent_fg", "#FAF6F0"},
        {"playback_accent", "#70402E"},
        {"highlight_bg", "#F2DFD4"},
        {"highlight_fg", "#282321"},
        {"reader_bg", "#FAF6F0"},
        {"reader_fg", "#282321"},
        {"badge_ok_bg", "#DCFCE7"},
        {"badge_ok_fg", "#166534"},
        {"badge_warn_bg", "#FEF3C7"},
        {"badge_warn_fg", "#92400E"}
    }},
    {"sepia", "Sepia", {
        {"bg", "#EDE3D1"},
        {"surface", "#F7EFE0"},
        {"surface_alt", "#E5D9C3"},
        {"border", "#CFC0A3"},
        {"text", "#382C20"},
        {"text_muted", "#705E4B"},
        {"accent", "#A35229"},
        {"primary", "#A35229"},
        {"progress", "#A35229"},
        {"accent_hover", "#8A421E"},
        {"accent_fg", "#FFFFFF"},
        {"playback_accent", "#A35229"},
        {"highlight_bg", "#F1D29B"},
        {"highlight_fg", "#261A0E"},
        {"reader_bg", "#FAF4E8"},
        {"reader_fg", "#34281C"},
        {"badge_ok_bg", "#DAE8D3"},
        {"badge_ok_fg", "#245027"},
        {"badge_warn_bg", "#F3DCB0"},
        {"badge_warn_fg", "#7A4813"}
    }}
};
}

const Theme &Theme::get(const QString &id)
{
    for (const auto &theme : themes) {
        if (theme.id == id)
            return theme;
    }
    return themes[0];
}

QColor Theme::color(const QString &role) const
{
    return QColor(colors.value(role));
}

QString Theme::stylesheet() const
{
    QFile file(":/reader.qss");
    if (!file.open(QIODevice::ReadOnly))
        return {};
    auto style = QString::fromUtf8(file.readAll());
    for (auto color = colors.cbegin(); color != colors.cend(); ++color)
        style.replace('@' + color.key() + '@', color.value());
    return style;
}
