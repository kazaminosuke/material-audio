// SPDX-License-Identifier: GPL-3.0-or-later
// Writes the colours the PC app works out, for the iPad app's tests to hold its
// own to (ipad/tools/color_goldens.sh builds and runs it).
#include "artwork/ArtworkPalette.h"
#include "cpp/cam/hct.h"
#include "cpp/scheme/scheme_content.h"
#include "cpp/scheme/scheme_tonal_spot.h"
#include "theme/MaterialScheme.h"
#include "theme/Themes.h"

#include <QImage>
#include <QTextStream>

using namespace swiftify;

namespace {

/// Theme::rolesFromSeed
MaterialScheme::Roles seeded(QRgb seed, bool dark, bool fidelity)
{
    using namespace material_color_utilities;
    const Hct hct(seed | 0xff000000u);
    return fidelity ? MaterialScheme::fromDynamicScheme(SchemeContent(hct, dark, 0.0))
                    : MaterialScheme::fromDynamicScheme(SchemeTonalSpot(hct, dark, 0.0));
}

/// 16 bits a channel: a mixed colour is not one of 8 bits
QString hex(const QColor &color)
{
    const QRgba64 value = color.rgba64();
    return QStringLiteral("%1%2%3%4").arg(value.red(), 4, 16, QLatin1Char('0')).arg(value.green(), 4, 16, QLatin1Char('0'))
        .arg(value.blue(), 4, 16, QLatin1Char('0')).arg(value.alpha(), 4, 16, QLatin1Char('0'));
}

QString line(const MaterialScheme::Roles &roles, bool wide)
{
    QString text;
    for (const QColor &color : roles) {
        text += wide ? hex(color) : QStringLiteral("%1").arg(color.rgb() & 0xffffff, 6, 16, QLatin1Char('0'));
    }
    return text;
}

/// a picture both apps can draw: bands, a gradient and noise, from a seed
QImage picture(int width, int height, quint32 seed)
{
    QImage image(width, height, QImage::Format_RGBA8888_Premultiplied);
    for (int y = 0; y < height; ++y) {
        uchar *row = image.scanLine(y);
        for (int x = 0; x < width; ++x) {
            quint32 noise = (quint32(x) * 374761393u + quint32(y) * 668265263u + seed) * 1274126177u;
            noise ^= noise >> 15;
            const quint32 band = (quint32(x) * 5 / quint32(width) + quint32(y) * 3 / quint32(height) * 7 + seed) * 2654435761u;
            const quint32 alpha = seed % 4 == 3 && x < width / 4 ? (y * 255u / quint32(height)) : 255u;
            for (int channel = 0; channel < 3; ++channel) {
                const quint32 base = (band >> (8 * channel)) & 0xff;
                const quint32 value = std::min(255u, base * 7 / 8 + ((noise >> (8 * channel)) & 0x1f));
                row[x * 4 + channel] = uchar(value * alpha / 255);
            }
            row[x * 4 + 3] = uchar(alpha);
        }
    }
    return image;
}

} // namespace

int main()
{
    QTextStream out(stdout);
    out << "// SPDX-License-Identifier: GPL-3.0-or-later\n"
           "// Written by ipad/tools/color_goldens.sh from the PC app's own code; do not edit.\n\n"
           "enum ColorGoldens {\n"
           "    /// seed, dark, fidelity, and the 49 roles as RRGGBB\n"
           "    static let seeded: [(UInt32, Bool, Bool, String)] = [\n";
    const QRgb seeds[] = {0xff3d8a, 0x1ed760, 0xe03a3e, 0x123456, 0xc8b48c, 0x808080, 0x000000, 0xffffff, 0x3d5afe, 0xffd54f, 0x4b0f6b, 0x0b7a75};
    for (const QRgb seed : seeds) {
        for (const bool dark : {false, true}) {
            for (const bool fidelity : {false, true}) {
                out << "        (0x" << QString::number(seed, 16).rightJustified(6, u'0') << ", " << (dark ? "true" : "false") << ", "
                    << (fidelity ? "true" : "false") << ", \"" << line(seeded(seed, dark, fidelity), false) << "\"),\n";
            }
        }
    }
    out << "    ]\n\n    /// theme, dark, and the 49 roles with 16 bits a channel\n"
           "    static let themes: [(String, String, Bool, String)] = [\n";
    for (const themes::Family &family : themes::families()) {
        for (const bool dark : {false, true}) {
            out << "        (\"" << family.id << "\", \"" << family.name << "\", " << (dark ? "true" : "false") << ", \""
                << line(themes::roles(dark ? family.dark : family.light, dark), true) << "\"),\n";
        }
    }
    out << "    ]\n\n    /// theme, dark, and the 47 derived colours with 16 bits a channel\n"
           "    static let derived: [(String, Bool, String)] = [\n";
    for (const char *id : {"spotify", "rosepine", "nord"}) {
        for (const bool dark : {false, true}) {
            const themes::Family *family = themes::find(QString::fromLatin1(id));
            MaterialScheme scheme;
            scheme.setRoles(themes::roles(dark ? family->dark : family->light, dark), dark);
            out << "        (\"" << id << "\", " << (dark ? "true" : "false") << ", \"";
            const QMetaObject *meta = scheme.metaObject();
            const int first = meta->indexOfProperty("subtext");
            for (int index = first; index < first + 47; ++index) {
                out << hex(meta->property(index).read(&scheme).value<QColor>());
            }
            out << "\"),\n";
        }
    }
    out << "    ]\n\n    /// halfway from the first seeded scheme to the second, 16 bits a channel\n    static let blended = \""
        << line(MaterialScheme::interpolate(seeded(seeds[0], true, true), seeded(seeds[1], true, true), 0.35), true)
        << "\"\n\n    /// width, height and seed of a picture, its five colours with 16 bits a channel, and their weights\n"
           "    static let palettes: [(Int, Int, UInt32, String, [Double])] = [\n";
    const QSize sizes[] = {{128, 128}, {128, 72}, {96, 128}, {100, 100}, {32, 32}};
    for (quint32 seed = 0; seed < 20; ++seed) {
        const QSize size = sizes[seed % 5];
        const auto palette = palette::extract(picture(size.width(), size.height(), seed * 7919 + seed % 4));
        out << "        (" << size.width() << ", " << size.height() << ", " << seed * 7919 + seed % 4 << ", \"";
        for (const QColor &color : palette->colors) out << hex(color);
        out << "\", [";
        for (qsizetype index = 0; index < palette->weights.size(); ++index) {
            out << (index ? ", " : "") << QString::number(palette->weights.at(index), 'g', 17);
        }
        out << "]),\n";
    }
    out << "    ]\n}\n";
    return 0;
}
