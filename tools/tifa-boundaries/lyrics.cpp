// SPDX-License-Identifier: GPL-3.0-or-later
#include "lyrics.h"

#include <QJsonObject>
#include <QRegularExpression>
#include <stdexcept>

namespace tifa {

Dictionaries loadDictionaries(const QString &dir)
{
    auto parse = [](const QByteArray &raw) {
        QHash<QString, QString> dict;
        for (const auto &row : QString::fromUtf8(raw).split('\n')) {
            const auto tab = row.indexOf('\t');
            if (tab > 0)
                dict.insert(row.left(tab), row.mid(tab + 1).trimmed());
        }
        return dict;
    };
    return {
        parse(verified(dir + "/ja.tsv", 4963,
              "fd0fae4354a3b36fd7691ec46ab1d95247cb52d93c60dad46df582eee3588e44")),
        parse(verified(dir + "/en.tsv", 3370331,
              "6604680f94ad57fcdbdc359d867e9f8d2267965f8793bcdbfbbc135c54c49903"))};
}

Text Dictionaries::parse(const QJsonArray &lines) const
{
    require(!lines.empty() && lines.size() <= maxPhones, "line-count");
    const QRegularExpression token(QStringLiteral(R"([a-zA-Z]+(?:['’][a-zA-Z]+)*|[ぁ-ゖァ-ヶー]+|[^\s])"),
                                   QRegularExpression::UseUnicodePropertiesOption);
    Text result;
    for (const auto &entry : lines) {
        const auto text = entry.toString();
        require(!text.isEmpty() && text.size() <= 2048, "bad-line");
        Line line;
        auto words = token.globalMatch(text);
        while (words.hasNext()) {
            auto match = words.next();
            auto word = match.captured();
            const auto at = match.capturedStart(), first = result.phones.size();
            if (word[0].unicode() < 128 && word[0].isLetter()) {
                const auto pronunciation = english.value(word.toLower().replace(u'’', u'\''));
                require(!pronunciation.isEmpty(), "unknown-english-word");
                for (const auto &phone : pronunciation.split(' ', Qt::SkipEmptyParts))
                    result.phones.append("en/" + phone);
            } else if (QStringLiteral(".,!?;:()\"「」！？。、…-").contains(word)) {
                continue;
            } else {
                // Katakana and hiragana share these UTF-16 code-unit offsets.
                for (auto &c : word)
                    if (c >= u'ァ' && c <= u'ヶ')
                        c = QChar(c.unicode() - 0x60);
                require(word[0] >= u'ぁ' && word[0] <= u'ゖ', "unsupported-text");
                for (qsizetype i = 0; i < word.size();) {
                    auto j = i + 1;
                    if (j < word.size() && QStringLiteral("ぁぃぅぇぉゃゅょゎ").contains(word[j]))
                        ++j;
                    const auto pronunciation = kana.value(word.mid(i, j - i));
                    require(!pronunciation.isEmpty(), "unknown-kana");
                    const auto left = result.phones.size();
                    for (const auto &phone : pronunciation.split(' ', Qt::SkipEmptyParts))
                        result.phones.append(phone);
                    while (j < word.size() && word[j] == u'ー')
                        ++j;
                    line.morae.append({at + i, j - i, left, result.phones.size()});
                    i = j;
                }
            }
            require(result.phones.size() > first && result.phones.size() <= maxPhones, "phone-count");
            line.words.append({at, word.size(), first, result.phones.size()});
        }
        require(!line.words.empty(), "empty-line");
        result.lines.append(line);
    }
    return result;
}

QJsonArray Text::project(const QJsonArray &spans) const
{
    require(spans.size() == phones.size(), "span-count");
    auto projectRanges = [&](const QList<Range> &ranges) {
        QJsonArray units;
        for (const auto &range : ranges)
            units.append(QJsonObject{{"at", range.at}, {"length", range.length},
                         {"start", spans[range.first].toArray().at(0)},
                         {"end", spans[range.after - 1].toArray().at(1)}});
        return units;
    };
    QJsonArray result;
    for (const auto &line : lines) {
        const auto words = projectRanges(line.words);
        result.append(QJsonObject{{"start", words.first().toObject().value("start")},
                                 {"end", words.last().toObject().value("end")},
                                 {"heard", true}, {"words", words}, {"morae", projectRanges(line.morae)}});
    }
    return result;
}

void testLyrics()
{
    Dictionaries d{{{"きゃ", "ja/ky ja/a"}, {"く", "ja/k ja/u"}}, {{"test", "t eh s t"}}};
    const auto parsed = d.parse({"キャー く", "Test!"});
    require(parsed.phones.size() == 8 && parsed.phones[0] == "ja/ky" &&
            parsed.phones[4] == "en/t", "dictionary");
    QJsonArray spans;
    for (int i = 0; i < 8; ++i)
        spans.append(QJsonArray{i * 10, i * 10 + 10});
    const auto lines = parsed.project(spans);
    const auto mora = lines[0].toObject().value("morae").toArray();
    require(mora[0].toObject().value("length").toInt() == 3 &&
            mora[1].toObject().value("at").toInt() == 4 &&
            lines[1].toObject().value("end").toInt() == 80, "range-projection");
    for (const auto &s : QStringList{"漢字", "ー", "", "unknown", "く♬", QString(257, u'く')}) {
        bool rejected = false;
        try { d.parse({s}); } catch (const std::runtime_error &) { rejected = true; }
        require(rejected, "unexpected-acceptance");
    }
    require(upsample(QByteArray(3200, '\0')) == QByteArray(9600, '\0'), "upsample");
}
} // namespace tifa
