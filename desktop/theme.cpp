#include "theme.h"

#include <QFile>

namespace {
const Theme themes[] = {
    {"dark", "Obsidian Dark", {
        {"bg", "#0B0D11"},
        {"surface", "#151922"},
        {"surface_alt", "#1A202B"},
        {"border", "#232936"},
        {"text", "#F8FAFC"},
        {"text_muted", "#94A3B8"},
        {"accent", "#38BDF8"},
        {"accent_hover", "#7DD3FC"},
        {"accent_fg", "#0B0D11"},
        {"playback_accent", "#A855F7"},
        {"highlight_bg", "#2D1D45"},
        {"highlight_fg", "#F8FAFC"},
        {"reader_bg", "#0B0D11"},
        {"reader_fg", "#F8FAFC"},
        {"badge_ok_bg", "#142938"},
        {"badge_ok_fg", "#7DD3FC"},
        {"badge_warn_bg", "#3C2A12"},
        {"badge_warn_fg", "#FCD34D"}
    }},
    {"light", "Light", {
        {"bg", "#F3F5F8"},
        {"surface", "#FFFFFF"},
        {"surface_alt", "#EAEFF5"},
        {"border", "#D5DCE6"},
        {"text", "#18202C"},
        {"text_muted", "#5C687A"},
        {"accent", "#2563EB"},
        {"accent_hover", "#1D4ED8"},
        {"accent_fg", "#FFFFFF"},
        {"playback_accent", "#2563EB"},
        {"highlight_bg", "#DBEAFE"},
        {"highlight_fg", "#1E3A8A"},
        {"reader_bg", "#FFFFFF"},
        {"reader_fg", "#1E293B"},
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
