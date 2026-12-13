# 歌唱向けの追加候補と境界比較（26/12/13）

同じ入力での行・語・拍の推定誤差を比較する。誤差は絶対値（ms）で、平均は対象の全境界を同じ重みとしたもの。P90/P95/P99 は昇順で対象数×各割合を切り上げた順位。音声の正解位置を後から与えて再同期する方式ではない。w2v-BERT 側に表示の保持時間が含まれるため、とくに終了側では保持時間と音響推定を混同しない。

[詳細集計](singing-alternatives-2026-12-13.csv)の `ge_*` は各閾値以上のずれの件数（分母は `matched`）、`clip_mae_stddev_ms` は対象区間ごとの平均絶対誤差の母標準偏差。グループ間で試料の違う比較はしない。CPU で測定。GPU 使用率・VRAM・CUDA・Vulkan・量子化はこの比較では未測定。

## HubertFA：歌唱用 ONNX ＋独自探索

[再現手順と入力制約](../../tools/hfa-boundaries/README.md)。44.1 kHz の音声を 12 秒単位、前後各 2 秒の文脈を付けて推論し、音素クラスと境界のロジットで曲を通した経路を求めた。公開重みの検証であり、配布元の Python 復号器をそのまま使った成績ではない。辞書は前回の TIFA 比較と同じ。歌詞・音声以外は推論に渡していない。取得した ONNX を変換・量子化せず、ネットワーク・ホーム・GPU から隔離した ONNX Runtime 1.29.0、CPU 3 スレッドで実行した。

ここでは [短尺の旧データ](singing-boundaries-2026-12-13.md)のうち、以下の確認済み 18 区間 78 行で同じ音声・歌詞・参照位置に対応した結果を載せる。テトと Chiaki は単独音から生成した合成歌唱。Jamendo は英語の人声で、単語と行の注釈を使用した。いずれも配信同期歌詞との一致度ではない。

|行開始 / 終了 MAE（ms）|行|HubertFA|w2v-BERT|TIFA 1.0-ST|
|---|---:|---:|---:|---:|
|重音テト T1～5|20|186.50 / 277.75|48.80 / 231.00|35.50 / 65.25|
|Chiaki U1～10|40|219.53 / 538.38|206.73 / 365.00|54.78 / 48.15|
|Jamendo J1～3|18|203.78 / 320.89|53.22 / 159.56|303.11 / 150.56|

Chiaki は U1～8 のみに限れば行開始平均で w2v-BERT より良かったが、英字混在を含む 10 区間全てでは逆転した。長い間奏を含む U8 の終了誤差は最大 7,939 ms。英語で行開始平均が TIFA より小さいことも、w2v-BERT より優れていることを意味しない。この結果を根拠とした一律の置換は行わない。

- 合成時の主旋律だけを与えると、テト T2～5 の 16 行で 225.19 / 345.44 → 72.44 / 52.94 ms、Chiaki U2～10 の 36 行で 241.00 / 597.33 → 104.22 / 134.47 ms。低音で伴奏が強い T3 は開始 444 → 41 ms、高音の U4 で 612 → 29 ms。合成時の主旋律を直接渡す対照試験で、伴奏のほか、ハーモニーやエコーといった加工も除かれる。**実際に分離器で改善した証拠ではない。** 集計の `-paired` は同一参照の伴奏付き、`-paired-dry` は主旋律のみ。上表と独立した追加 13 楽曲ではない。
- 同じセッションで二度推論し、全音素境界が 18/18 件一致した。初回は入力・SHA-256 の照合・モデルのロードを含み、辞書と再サンプリングは除く。2 回目は推論・復号のみ。各区間の中央値、CPU は 1 コア 100%、RSS は最大値。
- C++ の経路・エラー試験、Python の長い歌詞・投影・入力制約の 3 試験に合格。別途、無音・長さの過不足・未対応音素・過大なヘッダー等 11 件で、結果を返さず終了したことを検査。

|対象|初回 / 反復（秒）|初回 / 反復 RTF|初回 CPU|RSS（MiB）|
|---|---:|---:|---:|---:|
|重音テト|1.243 / 0.546|0.131 / 0.056|246%|1,074.9|
|Chiaki|1.314 / 0.611|0.125 / 0.058|252%|1,075.6|
|Jamendo|2.654 / 1.946|0.104 / 0.077|276%|1,072.2|

## MBFA Japanese：発話モデルを歌唱に用いた対照実験

[従来の短尺ケース](singing-boundaries-2026-12-13.md)の日本語の仮名 24/24 件、計 80 行で推定結果を得た。Chiaki は U1～U9。英字を含む U10 は読みの辞書で受け付けず除外、英語 3 件は対象外。英語を読み飛ばしたり、他のモデルで埋めたりしていない。**通常の仮名文字列**を使い、時刻や正解音素列を与えていない。TIFA と w2v-BERT の記録は[前回](tifa-native-2026-12-13.md)と同じ入力の結果を再利用。PCM の SHA-256 を照合し、行位置を対応させて計算した。

|行開始 / 終了 MAE（ms）|行|MBFA|w2v-BERT|TIFA 1.0-ST|
|---|---:|---:|---:|---:|
|重音テト・合成|20|410.35 / 634.00|48.80 / 231.00|35.50 / 65.25|
|Chiaki・合成、仮名のみ|36|598.50 / 706.56|224.69 / 379.47|57.81 / 51.86|
|PJS・人声|24|193.54 / 113.83|43.33 / 313.38|11.42 / 6.46|

PJS のモーラ相当の中央値は開始・終了とも 9 ms。一方、最大は両方 3,366 ms。行開始平均は 3 群全てで w2v-BERT より悪い。PJS の行末は表示用保持を含む w2v-BERT より短く、誤差も少ないが TIFA に優らなかった。**この発音対応表と重みの組み合わせ**では自動補正には使わない。MBFA の発話精度や、異なる G2P での性能を判定したものではない。

- 実装は下表の固定コミットの `p4mbfa`。モデル推論と復号部分だけを、ネットワーク・個人ホーム・GPU なしの一時作業領域で使用した。ファイル・Hub 自動ロードと学習チェックポイントの経路を除き、`torch.load` の呼出しを禁止。JSON（SHA-256 `030454368b89e8b949e245f5c7a03b5f60ff853781a1f5a9676dbbb81833d152`）と SafeTensors（`413c174b3914bb191fdc3a8c444573f1ab2d7138ba699797b32f54c12086329b`）を別々に照合して `MbfaAligner(config, state, "cpu")` を生成。リリース設定の復号器と 1 ケースごとの RMS 正規化、サブフレーム補間を使用。
- 発音は [TIFA 比較用](../../tools/tifa-boundaries/compare.py)の仮名辞書から得た。日本語の接頭辞を除き、`N→ɴ, r→ɾ, y→j, g→ɡ, u→ɯ, sh→ɕ, j→ʑ, f→ɸ, w→ɰ, ch→tɕ, ts→ts, hy→ç`。残りの拗音は子音に `j` を付け、他はそのまま。1 文字 1 トークン。`align` の無音を除き、トークン列の完全一致を検査。複数トークンに分かれた音素は先頭の開始と最後の終了を採用し、ms に丸めて元の位置に投影した。公式の standard_g2p と同一であるとはみなさない。
- PyTorch 2.15.0、CPU 3 スレッド、16 kHz S16LE。モデル生成は 2 回（0.080 / 0.085 秒、重みのファイル入出力・検算・Python 起動を除く）。読み込み後の推論と復号の中央値はテト 0.572 秒・RTF 0.059、Chiaki 0.664 秒・0.065、PJS 0.889 秒・0.071。CPU 時間 / 実時間の中央値はそれぞれ 280 / 280 / 277%（1 コア 100%）。プロセス最大 RSS は合成 943.6 MiB、PJS 900.2 MiB。プロセスを再利用しているため区間別の単独ピークとは異なる。

## 配布元の再確認と選択（26/12/13）

ここでいう「公開」は、ログインせず取得できるファイルがあるという意味。無条件の改変・再配布許可とは異なる。どの重み・第三者コード・個別の音声・歌詞も配布物や更新カタログには加えていない。

|候補|一次情報から分かったこと|今回の扱い|
|---|---|---|
|[HubertFA v0.0.7](https://github.com/wolfgitpr/HubertFA/releases/tag/v0.0.7)|歌唱用。本文は中国語と日本語ローマ字、タイトルと語彙は英語も含む。25/12/30 公開、リポジトリ最終 push 26/03/19。[コード](https://github.com/wolfgitpr/HubertFA/blob/v0.0.7/LICENSE)は Apache-2.0。公開 ZIP は 256,589,553 B、ONNX は 415,220,874 B、語彙は 4,093 B。ZIP 内に重み固有の利用・再配布条項なし。|[案内されている推論用途](https://github.com/wolfgitpr/HubertFA/blob/v0.0.7/README.MD)のローカル検証のみ。英語は探索的な試験。中国語 HuBERT を使うこの歌唱モデルは、Swiftify の既存 Japanese HuBERT v4 や SingAlign の英語版ではない。学習音源との重複は不明。|
|[Tabahi/mbfa-japanese](https://huggingface.co/Tabahi/mbfa-japanese/tree/6ac8b7cab092527d4e101f3454e56d95d6152cf5)|26/10/09 公開、[実装](https://github.com/tabahi/bfa_models/tree/c703cf08fd8a33112eecda2871aba6a03a0a655c/p4mbfa)は 26/11/22 更新。実装・重みとも AGPL-3.0 表示。日本語 FLEURS 7 時間の**発話**学習で、幹は別言語モデルから継承。5 ms フレーム、28 記号。公表のフレーム正解率は自身の整列に対する整合度で、歌唱の境界精度ではない。|配布の 58,769,452 B の SafeTensors を検証用に利用。学習用 ckpt は未取得。公表された日本語学習分に本試験の歌唱は挙がっていないが、全ての事前学習との非重複は保証できない。|
|[Leskior/BFA](https://github.com/Leskior/bfa)|日本語・英語を含む 7 言語の歌唱。500 fps は出力格子であり実測精度ではない。26/08/17 最終 push。[研究・学習用途](https://github.com/Leskior/bfa#license)のコード。|[公開リリース](https://github.com/Leskior/bfa/releases) 0 件、main の再帰ファイル一覧でも推論用重みを特定できず。MBFA とは別。未実行。|
|[SOFA](https://github.com/qiuqiao/SOFA)|歌唱用、MIT の実装、26/09/02 最終 push。[公式 v1.0.1](https://github.com/qiuqiao/SOFA/releases/tag/v1.0.1) の多言語・中国語 ZIP と日本語の第三者重みは別。[日本語 Test2_Plus](https://github.com/Greenleaf2001/SOFA_Models/releases/tag/JPN_Test2_Plus) は商用非承認。[akm_ja](https://github.com/qiuqiao/SOFA/discussions/49) の学習に PJS が含まれる。[英語 tgm v100](https://github.com/qiuqiao/SOFA/discussions/31) はラベル作業後の成果物等とモデル自体の扱いを区別。|ONNX 書き出し機能があっても、当該日本語・英語重みを安全にロードできる検証済み配布物とは同義でない。日本語・英語の ckpt を実行せず。前回の[資料](../singing-boundary-candidates.md)も参照。|
|[pymaster/SingAlign](https://huggingface.co/pymaster/SingAlign/tree/ded3fd49ef588759fc62347fc8a332c8f67706cc)|26/09/16 更新。英語 v2 は 54,138,536 B の ckpt のほかに [HuBERT 英語エンコーダ](https://huggingface.co/facebook/hubert-base-ls960) が必要。中国語とは別。カードはコード MIT、重み CC BY-NC-SA 4.0、非商用研究用と明記。NUS-48E 等の個別条件あり。|[配布元が案内する GitHub](https://github.com/pymaster17/SingAlign) 本体・API・main の README はこの確認時に全て HTTP 404。重みは公開中だが、ソース・利用条件の再照合と安全な変換を完了できず、未実行。|
|[Silasimo/HubertFA-combined](https://huggingface.co/Silasimo/HubertFA-combined/tree/ab485c3e1b6323e9a0fcb3252a9421e5348dc217)|26/08/02 更新。英語。合成独唱 SynthGT と GTSinger の併用。CC BY-NC-SA 4.0。|54,141,290 B の ckpt のみ。英語圏の合成歌唱の次期候補で、日本語の有用性は不明。未実行。|
|[RomajiASR](https://github.com/Xiantaidu/RomajiASR/releases/tag/v1.0.0)|日本語歌唱で追加学習した音素 CTC。26/09/03 最終 push。コード Apache-2.0。ONNX ZIP 175,792,074 B、SafeTensors ZIP 351,633,921 B。|[作者の説明](https://github.com/Xiantaidu/RomajiASR)では転写が主用途で、整列は実験的。重み別条件と時系列ロジットが取得できるかを要確認。自由転写は対象外なので未実行。|
|[VocalAlignerGUI](https://github.com/hataori-p/VocalAlignerGUI)|日本語向けの粗い位置推定＋境界補正の ONNX。26/03/11 最終 push。アプリは MIT。[配布](https://github.com/hataori-p/VocalAlignerGUI/releases/tag/v0.1.2-alpha)は Windows 版 ZIP。|学習コードは別プロジェクトと説明されている。重みの配布条件・学習データを確認できず、Windows 実行ファイルは使用していない。|

[NextFire の日本語カラオケ MMS](../../tools/pyshiro/README.md) は以前の 4 抜粋の検証を参照。試料数・使用モデルの違う既存結果を今回の実測に混ぜていない。
