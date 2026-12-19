/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

#include "render/LyricTextItem.h"

#include "app/Settings.h"

#include <QFontInfo>
#include <QFontMetricsF>
#include <QMetaObject>
#include <QPainter>
#include <QQuickWindow>
#include <QSGGeometry>
#include <QSGGeometryNode>
#include <QSGMaterial>
#include <QSGMaterialShader>
#include <QSGNode>
#include <QSGRendererInterface>
#include <QSGTextNode>
#include <QSGTexture>
#include <QTextOption>
#include <QtMath>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <utility>

namespace swiftify {

namespace {

/// Transparent overhang margin (logical px) around the rasterized lyric quad.
constexpr qreal kSweepPad = 4.0;
/// Cap GPU glyph texture dimension so absurdly large items fall back cleanly.
constexpr int kMaxSweepTextureSide = 4096;

struct SweepParams {
    float sungColor[4] = {0, 0, 0, 0};
    float upcomingColor[4] = {0, 0, 0, 0};
    float sweep[4] = {-1e6f, -1e6f, 0, 0};
};
static_assert(sizeof(SweepParams) == 48);

void packPremul(const QColor &color, float out[4])
{
    const float a = color.alphaF();
    out[0] = color.redF() * a;
    out[1] = color.greenF() * a;
    out[2] = color.blueF() * a;
    out[3] = a;
}

class SweepMaterial : public QSGMaterial {
public:
    explicit SweepMaterial(std::unique_ptr<QSGTexture> glyphs)
        : texture(std::move(glyphs))
    {
        setFlag(Blending);
        setFlag(RequiresFullMatrix);
    }

    QSGMaterialType *type() const override
    {
        static QSGMaterialType kind;
        return &kind;
    }

    QSGMaterialShader *createShader(QSGRendererInterface::RenderMode) const override;

    int compare(const QSGMaterial *other) const override
    {
        const auto *those = static_cast<const SweepMaterial *>(other);
        if (texture.get() != those->texture.get()) {
            return texture.get() < those->texture.get() ? -1 : 1;
        }
        return std::memcmp(&params, &those->params, sizeof(params));
    }

    std::unique_ptr<QSGTexture> texture;
    SweepParams params;
};

class SweepShader : public QSGMaterialShader {
public:
    SweepShader()
    {
        setShaderFileName(VertexStage, QStringLiteral(":/shaders/lyric_sweep.vert.qsb"));
        setShaderFileName(FragmentStage, QStringLiteral(":/shaders/lyric_sweep.frag.qsb"));
    }

    bool updateUniformData(RenderState &state, QSGMaterial *newMaterial, QSGMaterial *oldMaterial) override
    {
        bool changed = false;
        char *data = state.uniformData()->data();
        if (!oldMaterial || state.isMatrixDirty()) {
            std::memcpy(data, state.combinedMatrix().constData(), 64);
            changed = true;
        }
        if (!oldMaterial || state.isOpacityDirty()) {
            const float opacity = state.opacity();
            std::memcpy(data + 64, &opacity, 4);
            changed = true;
        }
        const auto *material = static_cast<const SweepMaterial *>(newMaterial);
        if (!oldMaterial || std::memcmp(data + 80, &material->params, sizeof(material->params)) != 0) {
            constexpr float zeroPad[3] = {0.0f, 0.0f, 0.0f};
            std::memcpy(data + 68, zeroPad, sizeof(zeroPad));
            std::memcpy(data + 80, &material->params, sizeof(material->params));
            changed = true;
        }
        return changed;
    }

    void updateSampledImage(RenderState &state, int binding, QSGTexture **texture, QSGMaterial *newMaterial,
                            QSGMaterial *) override
    {
        if (binding != 1) {
            return;
        }
        QSGTexture *glyphs = static_cast<SweepMaterial *>(newMaterial)->texture.get();
        if (glyphs) {
            glyphs->commitTextureOperations(state.rhi(), state.resourceUpdateBatch());
        }
        *texture = glyphs;
    }
};

QSGMaterialShader *SweepMaterial::createShader(QSGRendererInterface::RenderMode) const
{
    return new SweepShader;
}

struct SweepVertex {
    float x, y;
    float u, v;
    float lx, ly;
};

const QSGGeometry::AttributeSet &sweepAttributes()
{
    static const QSGGeometry::Attribute attributes[] = {
        QSGGeometry::Attribute::createWithAttributeType(0, 2, QSGGeometry::FloatType, QSGGeometry::PositionAttribute),
        QSGGeometry::Attribute::createWithAttributeType(1, 2, QSGGeometry::FloatType, QSGGeometry::TexCoordAttribute),
        QSGGeometry::Attribute::createWithAttributeType(2, 2, QSGGeometry::FloatType, QSGGeometry::UnknownAttribute),
    };
    static const QSGGeometry::AttributeSet set = {3, sizeof(SweepVertex), attributes};
    return set;
}

class SweepNode : public QSGGeometryNode {
public:
    SweepNode(quint64 generation, std::unique_ptr<QSGTexture> glyphs)
        : rasterRevision(generation)
    {
        auto *geometry = new QSGGeometry(sweepAttributes(), 4);
        geometry->setDrawingMode(QSGGeometry::DrawTriangleStrip);
        setGeometry(geometry);
        setFlag(OwnsGeometry);
        setMaterial(new SweepMaterial(std::move(glyphs)));
        setFlag(OwnsMaterial);
    }

    void setQuad(const QRectF &rect)
    {
        const float left = float(rect.left());
        const float top = float(rect.top());
        const float right = float(rect.right());
        const float bottom = float(rect.bottom());
        auto *vertices = static_cast<SweepVertex *>(geometry()->vertexData());
        vertices[0] = {left, top, 0.0f, 0.0f, left, top};
        vertices[1] = {right, top, 1.0f, 0.0f, right, top};
        vertices[2] = {left, bottom, 0.0f, 1.0f, left, bottom};
        vertices[3] = {right, bottom, 1.0f, 1.0f, right, bottom};
        markDirty(DirtyGeometry);
    }

    SweepMaterial *sweepMaterial() { return static_cast<SweepMaterial *>(material()); }

    quint64 rasterRevision;
};

class SweepClip : public QSGOpacityNode {
public:
    SweepClip()
    {
        auto *geometry = new QSGGeometry(QSGGeometry::defaultAttributes_Point2D(), 4);
        geometry->setDrawingMode(QSGGeometry::DrawTriangleStrip);
        clip->setGeometry(geometry);
        clip->setFlag(QSGNode::OwnsGeometry);
        clip->setIsRectangular(true);
        appendChildNode(clip);
    }

    void reveal(const QRectF &rect, qreal opacity = 1)
    {
        setOpacity(rect.isEmpty() ? 0 : opacity);
        if (rect.isEmpty() || rect == clip->clipRect()) return;
        clip->setClipRect(rect);
        QSGGeometry::updateRectGeometry(clip->geometry(), rect);
        clip->markDirty(QSGNode::DirtyGeometry);
    }

    QSGClipNode *clip = new QSGClipNode;
};

/// fallback sweep edge steps used only when the GPU shader path is unavailable
constexpr int EdgeSteps = 7;

struct TextNodes : QSGNode {
    explicit TextNodes(quint64 generation) : revision(generation) {}
    quint64 revision;
    /// for each row what is sung of it, then the steps of the edge
    QList<SweepClip *> sweeps;
};

} // namespace

LyricTextItem::LyricTextItem(QQuickItem *parent) : QQuickItem(parent)
{
    setFlag(ItemHasContents);
    m_layout.setCacheEnabled(true);
    QTextOption option;
    option.setWrapMode(QTextOption::WrapAtWordBoundaryOrAnywhere);
    m_layout.setTextOption(option);
    if (Settings *settings = Settings::instance()) {
        connect(settings, &Settings::zoomChanged, this, &LyricTextItem::markRasterDirty);
    }
}

void LyricTextItem::setText(const QString &text)
{
    if (m_text == text) return;
    m_text = text;
    relayout();
    emit textChanged();
}

void LyricTextItem::setFont(const QFont &font)
{
    if (m_font == font) return;
    m_font = font;
    relayout();
    emit fontChanged();
}

void LyricTextItem::setColor(const QColor &color)
{
    if (m_color == color) return;
    m_color = color;
    ++m_textRevision;
    m_renderedAdvance = -1;
    update();
    emit colorsChanged();
}

void LyricTextItem::setUpcomingColor(const QColor &color)
{
    if (m_upcoming == color) return;
    m_upcoming = color;
    if (!m_runs.isEmpty()) {
        ++m_textRevision;
        m_renderedAdvance = -1;
        update();
    }
    emit colorsChanged();
}

void LyricTextItem::setModel(LyricsModel *model)
{
    if (m_model == model) return;
    if (m_model) disconnect(m_model, nullptr, this, nullptr);
    m_model = model;
    if (model) {
        connect(model, &LyricsModel::modelReset, this, &LyricTextItem::updateTimings);
        connect(model, &QObject::destroyed, this, &LyricTextItem::updateTimings);
    }
    updateTimings();
    emit modelChanged();
}

void LyricTextItem::setTimedRow(int row)
{
    if (m_timedRow == row) return;
    m_timedRow = row;
    updateTimings();
    emit timedRowChanged();
}

void LyricTextItem::setBackground(bool background)
{
    if (m_background == background) return;
    m_background = background;
    updateTimings();
    emit backgroundChanged();
}

void LyricTextItem::setHorizontalAlignment(Qt::Alignment alignment)
{
    alignment &= Qt::AlignHorizontal_Mask;
    if (m_alignment == alignment) return;
    m_alignment = alignment;
    relayout();
    emit horizontalAlignmentChanged();
}

void LyricTextItem::setPositionMs(qreal positionMs)
{
    if (!std::isfinite(positionMs) || m_positionMs == positionMs) return;
    m_positionMs = positionMs;
    const qreal next = sungAdvance();
    const qreal total = m_rows.isEmpty() ? 0 : m_rows.constLast().advanceBefore + m_rows.constLast().advance;
    const bool reachedBoundary = (next != m_renderedAdvance) && (next <= 0 || (total > 0 && next >= total));
    if (reachedBoundary || std::abs(m_renderedAdvance - next) >= 0.15) {
        m_renderedAdvance = next;
        update();
    }
    emit positionChanged();
}

void LyricTextItem::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry)
{
    QQuickItem::geometryChange(newGeometry, oldGeometry);
    if (newGeometry.width() != oldGeometry.width()) {
        relayout();
    } else if (newGeometry.height() != oldGeometry.height() && !m_runs.isEmpty()) {
        markRasterDirty();
    }
}

void LyricTextItem::itemChange(ItemChange change, const ItemChangeData &value)
{
    QQuickItem::itemChange(change, value);
    if ((change == ItemSceneChange && value.window) || change == ItemDevicePixelRatioHasChanged) {
        if (Settings *settings = Settings::instance()) {
            disconnect(settings, &Settings::zoomChanged, this, &LyricTextItem::markRasterDirty);
            connect(settings, &Settings::zoomChanged, this, &LyricTextItem::markRasterDirty);
        }
        if (!m_runs.isEmpty()) markRasterDirty();
    } else if (change == ItemVisibleHasChanged && value.boolValue && m_rasterDirty && !m_runs.isEmpty()) {
        polish();
    }
}

void LyricTextItem::updatePolish()
{
    if (!m_rasterDirty) return;
    rasterize();
}

void LyricTextItem::releaseResources()
{
    m_rasterImage = QImage{};
    m_rasterRect = QRectF{};
    m_rasterDirty = !m_runs.isEmpty();
}

void LyricTextItem::setRuby(const QVariantList &ruby)
{
    if (m_ruby == ruby) return;
    m_ruby = ruby;
    relayout();
    emit rubyChanged();
}

/// how tall the kana are beside the words they are over
static constexpr qreal RubyScale = 0.44;

void LyricTextItem::relayout()
{
    m_layout.clearLayout();
    m_kana.clear();
    QFont layoutFont = m_font;
    layoutFont.setStyleStrategy(QFont::StyleStrategy(layoutFont.styleStrategy() | QFont::NoSubpixelAntialias));
    m_layout.setFont(layoutFont);
    m_softness = QFontInfo(m_font).pixelSize() * 0.8;
    QTextOption option = m_layout.textOption();
    option.setAlignment(m_alignment);
    m_layout.setTextOption(option);
    m_layout.setText(QString(m_text).replace(u'\n', QChar::LineSeparator));
    m_rows.clear();
    qreal height = 0;
    qreal advance = 0;
    QFont small = layoutFont;
    if (m_font.pixelSize() > 0) small.setPixelSize(std::max(1, qRound(m_font.pixelSize() * RubyScale)));
    else small.setPointSizeF(std::max(1.0, m_font.pointSizeF() * RubyScale));
    // every row makes the room, so that the rows of a line stay even
    const qreal over = m_ruby.size() >= 3 ? std::ceil(QFontMetricsF(small).height() * 0.9) : 0;
    if (!m_text.isEmpty() && width() > 0) {
        m_layout.beginLayout();
        for (QTextLine line = m_layout.createLine(); line.isValid(); line = m_layout.createLine()) {
            line.setLineWidth(width());
            height += over;
            line.setPosition(QPointF(0, height));
            const qreal rowAdvance = line.horizontalAdvance();
            const qreal rowHeight = std::ceil(line.height());
            // the aligned start of the row's glyphs
            const qreal rowX = line.naturalTextRect().x();
            m_rows.append({line.textStart() + line.textLength(), advance, rowAdvance, rowX, height, rowHeight});
            advance += rowAdvance;
            height += rowHeight;
        }
        m_layout.endLayout();
    }
    if (over > 0) layRuby(small, over);
    setImplicitHeight(height);
    updateTimings();
    emit layoutChanged();
}

void LyricTextItem::layRuby(const QFont &font, qreal over)
{
    for (qsizetype index = 0; index + 2 < m_ruby.size(); index += 3) {
        const int at = m_ruby.at(index).toInt();
        const int end = at + m_ruby.at(index + 1).toInt();
        const QString kana = m_ruby.at(index + 2).toString();
        if (at < 0 || end <= at || end > m_text.size() || kana.isEmpty()) continue;
        // a word broken over two rows has its kana where it begins
        const auto line = m_layout.lineForTextPosition(at);
        if (!line.isValid()) continue;
        const qreal from = line.cursorToX(at);
        const qreal to = line.cursorToX(std::min(end, line.textStart() + line.textLength()));
        auto layout = std::make_shared<QTextLayout>(kana, font);
        layout->beginLayout();
        auto row = layout->createLine();
        row.setLineWidth(1 << 20);
        layout->endLayout();
        const qreal wide = row.naturalTextWidth();
        const qreal x = std::clamp((from + to - wide) / 2, qreal(0), std::max(qreal(0), width() - wide));
        m_kana.append({std::move(layout), QPointF(x, line.y() - over + 1)});
    }
}

qreal LyricTextItem::advanceAt(int cursor) const
{
    const auto row = std::lower_bound(m_rows.cbegin(), m_rows.cend(), cursor,
        [](const VisualRow &line, int offset) { return line.textEnd < offset; });
    if (row == m_rows.cend()) return 0;
    if (cursor == row->textEnd) return row->advanceBefore + row->advance;
    const auto line = m_layout.lineAt(int(row - m_rows.cbegin()));
    return row->advanceBefore + std::clamp(line.cursorToX(cursor) - row->x, qreal(0), row->advance);
}

void LyricTextItem::updateTimings()
{
    m_runs.clear();
    const auto *line = m_model ? m_model->lineAt(m_timedRow) : nullptr;
    const QString *cuedText = line ? (m_background ? &line->background : &line->words) : nullptr;
    if (line && *cuedText == m_text && !m_rows.isEmpty()) {
        for (const auto &word : m_background ? line->backgroundTimings : line->timings) {
            if (word.endTimeMs <= word.startTimeMs || word.offset < 0 || word.length <= 0
                || word.offset + word.length > m_text.size()) continue;
            const qreal from = advanceAt(int(word.offset));
            const qreal to = advanceAt(int(word.offset + word.length));
            if (to <= from) continue;
            if (!m_runs.isEmpty() && m_runs.last().beginMs == word.startTimeMs
                && m_runs.last().endMs == word.endTimeMs) {
                m_runs.last().to = std::max(m_runs.last().to, to);
            } else {
                m_runs.append({word.startTimeMs, word.endTimeMs, from, to});
            }
        }
    }
    invalidateNodes();
}

void LyricTextItem::invalidateNodes()
{
    ++m_textRevision;
    m_renderedAdvance = -1;
    markRasterDirty();
}

void LyricTextItem::markRasterDirty()
{
    m_rasterDirty = true;
    if (m_runs.isEmpty() || m_rows.isEmpty()) {
        m_rasterImage = QImage{};
        m_rasterRect = QRectF{};
        m_rasterDirty = false;
    } else if (window()) {
        polish();
    }
    update();
}

void LyricTextItem::rasterize()
{
    m_rasterDirty = false;
    const qreal itemHeight = std::max(height(), implicitHeight());
    if (m_runs.isEmpty() || m_rows.isEmpty() || width() <= 0 || itemHeight <= 0) {
        m_rasterImage = QImage{};
        m_rasterRect = QRectF{};
        return;
    }
    const qreal zoom = Settings::instance() && Settings::instance()->zoom() > 0 ? Settings::instance()->zoom() : 1.0;
    const qreal dpr = window() ? window()->effectiveDevicePixelRatio() : 1.0;
    const qreal scale = std::clamp(dpr * zoom, qreal(1.0), qreal(4.0));
    const qreal logicalW = width() + 2 * kSweepPad;
    const qreal logicalH = itemHeight + 2 * kSweepPad;
    const int pixelW = std::max(1, qCeil(logicalW * scale));
    const int pixelH = std::max(1, qCeil(logicalH * scale));
    if (pixelW > kMaxSweepTextureSide || pixelH > kMaxSweepTextureSide) {
        m_rasterImage = QImage{};
        m_rasterRect = QRectF{};
        return;
    }

    QImage image(pixelW, pixelH, QImage::Format_RGBA8888_Premultiplied);
    image.fill(Qt::transparent);
    QPainter painter(&image);
    painter.setRenderHints(QPainter::Antialiasing | QPainter::TextAntialiasing);
    painter.scale(scale, scale);
    painter.translate(kSweepPad, kSweepPad);
    painter.setPen(Qt::white);
    m_layout.draw(&painter, QPointF(0, 0));
    for (const auto &kana : std::as_const(m_kana)) {
        kana.layout->draw(&painter, kana.at);
    }
    painter.end();

    m_rasterImage = std::move(image);
    m_rasterRect = QRectF(-kSweepPad, -kSweepPad, qreal(pixelW) / scale, qreal(pixelH) / scale);
    ++m_rasterRevision;
    ++m_rasterCount;
    update();
}

void LyricTextItem::computeSweep(qreal sung, float out[4]) const
{
    const qreal total = m_rows.isEmpty() ? 0 : m_rows.constLast().advanceBefore + m_rows.constLast().advance;
    if (m_rows.isEmpty() || total <= 0 || sung <= 0) {
        out[0] = -1e6f;
        out[1] = -1e6f;
        out[2] = 0.0f;
        out[3] = 0.0f;
        return;
    }
    if (sung >= total) {
        out[0] = 1e6f;
        out[1] = 1e6f;
        out[2] = 0.0f;
        out[3] = 0.0f;
        return;
    }
    qsizetype active = m_rows.size() - 1;
    for (qsizetype i = 0; i < m_rows.size(); ++i) {
        const auto &row = m_rows.at(i);
        if (sung <= row.advanceBefore + row.advance) {
            active = i;
            break;
        }
    }
    const auto &row = m_rows.at(active);
    const qreal sungHere = std::clamp(sung - row.advanceBefore, qreal(0), row.advance);
    const float top = active > 0 ? float(m_rows.at(active - 1).y + m_rows.at(active - 1).height) : -1e6f;
    const float bottom = active + 1 < m_rows.size() ? float(row.y + row.height) : 1e6f;
    if (sungHere <= 0) {
        out[0] = top;
        out[1] = top;
        out[2] = 0.0f;
        out[3] = 0.0f;
        return;
    }
    if (sungHere >= row.advance) {
        out[0] = bottom;
        out[1] = bottom;
        out[2] = 0.0f;
        out[3] = 0.0f;
        return;
    }
    const qreal edge = std::min({m_softness, 2 * sungHere, 2 * (row.advance - sungHere)});
    out[0] = top;
    out[1] = bottom;
    out[2] = float(row.x + sungHere);
    out[3] = edge > 0.5 ? float(1.0 / edge) : 0.0f;
}

qreal LyricTextItem::sungAdvance() const
{
    const auto next = std::upper_bound(m_runs.cbegin(), m_runs.cend(), m_positionMs,
        [](qreal position, const Run &run) { return position < run.beginMs; });
    if (next == m_runs.cbegin()) return 0;
    const auto &current = *std::prev(next);
    const qreal progress = std::clamp((m_positionMs - current.beginMs) / (current.endMs - current.beginMs),
                                      qreal(0), qreal(1));
    return std::lerp(current.from, current.to, progress);
}

QSGNode *LyricTextItem::updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *)
{
    if (m_rows.isEmpty() || !window()) {
        delete oldNode;
        m_usingGpuSweep.store(false, std::memory_order_relaxed);
        return nullptr;
    }
    const bool timed = !m_runs.isEmpty();
    const qreal sung = sungAdvance();
    const auto *renderer = window()->rendererInterface();
    const bool softwareBackend = !renderer || renderer->graphicsApi() == QSGRendererInterface::Software;

    if (timed && !softwareBackend) {
        if (!m_rasterImage.isNull()) {
            SweepNode *sweepNode = nullptr;
            if (oldNode && oldNode->type() == QSGNode::GeometryNodeType) {
                auto *existing = static_cast<SweepNode *>(oldNode);
                if (existing->rasterRevision == m_rasterRevision) {
                    sweepNode = existing;
                }
            }
            if (!sweepNode) {
                std::unique_ptr<QSGTexture> glyphs(
                    window()->createTextureFromImage(m_rasterImage, QQuickWindow::TextureHasAlphaChannel));
                if (glyphs) {
                    glyphs->setFiltering(QSGTexture::Linear);
                    glyphs->setHorizontalWrapMode(QSGTexture::ClampToEdge);
                    glyphs->setVerticalWrapMode(QSGTexture::ClampToEdge);
                    delete oldNode;
                    oldNode = nullptr;
                    sweepNode = new SweepNode(m_rasterRevision, std::move(glyphs));
                    sweepNode->setQuad(m_rasterRect);
                }
            }
            if (sweepNode) {
                auto *material = sweepNode->sweepMaterial();
                packPremul(m_color, material->params.sungColor);
                packPremul(m_upcoming, material->params.upcomingColor);
                computeSweep(sung, material->params.sweep);
                sweepNode->markDirty(QSGNode::DirtyMaterial);
                m_usingGpuSweep.store(true, std::memory_order_relaxed);
                return sweepNode;
            }
        } else if (m_rasterDirty) {
            QMetaObject::invokeMethod(this, &QQuickItem::polish, Qt::QueuedConnection);
        }
    }

    // Untimed lines and software/oversize fallback use plain QSGTextNode.
    if (oldNode && oldNode->type() != QSGNode::BasicNodeType) {
        delete oldNode;
        oldNode = nullptr;
    }
    auto *nodes = static_cast<TextNodes *>(oldNode);
    if (!nodes || nodes->revision != m_textRevision) {
        delete nodes;
        auto *base = window()->createTextNode();
        if (!base) {
            m_usingGpuSweep.store(false, std::memory_order_relaxed);
            return nullptr;
        }
        nodes = new TextNodes(m_textRevision);
        base->setColor(timed ? m_upcoming : m_color);
        base->addTextLayout({}, &m_layout);
        for (const auto &kana : std::as_const(m_kana)) base->addTextLayout(kana.at, kana.layout.get());
        nodes->appendChildNode(base);
        if (timed) {
            for (int index = 0; index < m_rows.size(); ++index) {
                // the kana over the row are sung with it
                const qreal above = index > 0 ? m_rows.at(index - 1).y + m_rows.at(index - 1).height : 0;
                for (int step = 0; step <= EdgeSteps; ++step) {
                    auto *sweep = new SweepClip;
                    auto *bright = window()->createTextNode();
                    bright->setColor(m_color);
                    bright->addTextLayout({}, &m_layout, -1, -1, index, 1);
                    for (const auto &kana : std::as_const(m_kana)) {
                        if (kana.at.y() >= above - 1 && kana.at.y() < m_rows.at(index).y) bright->addTextLayout(kana.at, kana.layout.get());
                    }
                    sweep->clip->appendChildNode(bright);
                    nodes->appendChildNode(sweep);
                    nodes->sweeps.append(sweep);
                }
            }
        }
    }
    const qreal softness = m_softness;
    for (qsizetype index = 0; index * (EdgeSteps + 1) < nodes->sweeps.size(); ++index) {
        auto *const *sweep = nodes->sweeps.constData() + index * (EdgeSteps + 1);
        const auto &row = m_rows.at(index);
        const qreal sungHere = std::clamp(sung - row.advanceBefore, qreal(0), row.advance);
        const qreal top = index > 0 ? m_rows.at(index - 1).y + m_rows.at(index - 1).height : 0;
        const qreal height = row.y + row.height - top;
        // the edge is soft, drawing in to nothing at either end of the row
        const qreal edge = std::min({softness, 2 * sungHere, 2 * (row.advance - sungHere)});
        const qreal from = row.x + sungHere - edge / 2;
        // Include glyph overhang at the outer edges of a fully sung row.
        const qreal bright = sungHere >= row.advance ? width() - row.x + 2 : sungHere - edge / 2;
        (*sweep)->reveal(sungHere > 0 ? QRectF(row.x - 2, top, bright + 2, height) : QRectF{});
        for (int step = 0; step < EdgeSteps; ++step) {
            const bool shown = sungHere > 0 && sungHere < row.advance && edge > 0.5;
            sweep[step + 1]->reveal(shown ? QRectF(from + edge * step / EdgeSteps, top, edge / EdgeSteps, height) : QRectF{},
                         1 - (step + 0.5) / EdgeSteps);
        }
    }
    m_usingGpuSweep.store(false, std::memory_order_relaxed);
    return nodes;
}

} // namespace swiftify
