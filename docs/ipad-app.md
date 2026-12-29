# iPad 版 Material Audio

`ipad/` の SwiftUI アプリ（iPadOS 17 以降）。PC 版 Material Audio の Material 3 Expressive UI を 1:1 で再現しつつ、PC 版と同じ Rust の `spotify-core`（およびオンデバイス歌詞タイミング `ipad/timing`）を静的ライブラリとしてリンクし、YouTube Music の閲覧・再生、ローカルファイルの取り込み・タグ編集・再生、オンデバイスでの歌詞タイミング補正（日本語と、任意でラテン文字）・ふりがな／ローマ字・漢字表記チェックを iPad 単体で完結させる。

PC との連携（いずれも任意、PC なしでも単体で動作）は次の 3 つ。

- **PC スピーカー**: 既存の [Material Audio Receiver](../receiver/README.md) と同じコードをアプリの 1 つの画面（`SpeakerHost` / `SpeakerDialog`）として統合。ローカル再生と PC スピーカー受信は排他制御。
- **ログインの暗号化引き継ぎ**: パスキー・ハードウェアキー等でアプリ内ログインが通らない場合、ペアリング済み PC に SA01 で頼み、PC の画面で許可された 1 回だけセッションを受け取る。
- **PC での歌詞タイミング補正（SA01）**: PC の画面で許可されると、PC の AI モデル（全言語・GPU 含む）で推定し、結果だけを受け取る。

## PC 版 1:1 UI と画面構成

- **デザインシステム・コンポーネント・モーション**: PC 版の `qml/`（全 184 ファイル）と同じトークン・配色（`third_party/material-color-utilities` による 49+47 ロール、16 テーマ＋アートワーク連動配色）、37 種類の Material 3 図形（`rounded-polygon-qmljs` 移植）、Google Sans Flex・Material Symbols Rounded フォント、ばねモーション、波形シークバー、48 バンドスペクトラムを iPad 向けに忠実に再現（Safe Area のクリップ防止のみ調整）。
- **ブラウズ・ライブラリ**: ホーム、検索（インクリメンタル検索・候補・履歴・YouTube Music URL 認識）、アルバム・アーティスト（Wikidata/Wikipedia/Wikimedia Commons アーティスト情報、Apple Music を先に探すロゴに対応）・プレイリスト、高評価・保存済み楽曲、再生履歴・履歴の一時停止、ローカルファイル（ソース管理・タグ編集・カバー設定）、スマートプレイリスト（12 項目ルール・6 テンプレート）、ローカル統計（期間切替・時間帯・曜日・年間ヒートマップ・CSV エクスポート）。
- **プレーヤー・イマーシブ表示**: フローティングプレーヤーバー、全画面イマーシブプレーヤー（歌詞、キュー、`LiquidBackdrop`、ダーク配色自動適用、手動優先キューとドラッグ並び替え、A-B ループ、クロスフェード／Automix、スリープタイマー、10 バンド EQ・AutoEq/Equalizer APO パラメトリック EQ・速度／ピッチ・クロスフィード・カラオケボーカル抑制、曲・コレクション別の再生プロファイル）。
- **設定**: PC 版と同じ構成（外観・言語・アイコン切替・再生・サウンド・プレーヤー・歌詞・AI・ライブラリ・プライバシー・アカウント・アプリ情報）に、iPad だけの「PC 連携」（ペアリング、PC スピーカー、PC での歌詞補正）と「設定をリセット」（確認あり。ログイン、ペアリング、履歴、音楽、歌詞は残る）を加えたもの＋横断検索。
- **背景**: イマーシブの `LiquidBackdrop` は PC の 4 段の描画（場、縦横のぼかし、合成）を Metal に移したもの（`BackdropRenderer.swift`）。PC のシェーダーが描いた画像との差を `BackdropTests` が確かめる。
- **再起動後の復元**: 曲、キュー、再生位置、シャッフル、リピートを `playback-state.json` と `playback-position.json` に保存し、次の起動で一時停止のまま戻す。再生するまで通信も読み込みもしない（`PlaybackState.swift`）。
- **PC 版と意図して変えている点**:
  - イマーシブは音量と全画面の切り替えを持たず、上のメニューを常に表示する。シークバーの上の波形は初期設定でオフ。長い曲名は 2 行にし、それでも入らなければ流す。
  - ジャケットから取った色は、イマーシブと、そこから開いたダイアログ・メニューだけに使う。ほかの画面は選んだテーマの色のまま。シークバーもジャケットの色で、灰色のジャケットなどで見分けにくいときだけ、再生済みを明るく、残りを薄くする（`ProgressColors`）。
  - 右側のサイドパネルを持たず、ホームやライブラリなどの画面は常に全幅で表示する。歌詞、キュー、スリープタイマー、サウンドはイマーシブの中だけにある。設定の「サウンドパネルを開く」と、歌詞ツールで始めた AI の補正は、イマーシブの該当するパネルを開く。
  - プレーヤーバーは曲名・アーティスト名を優先し、歌詞、キュー、スリープタイマー、サウンド、音量のボタンを置かない。右上の「再生」メニューにも置かない。
  - ダイアログは外側のタップでも閉じる（歌詞、タグ、ルール、プレイリストの編集、ログイン、ペアリングは、入力を失わないよう閉じずにキーボードだけを下げる）。サブメニューは同じメニュー内で切り替わる。キューの長押しは並べ替えの開始（メニューは「その他」から開く）。
  - リスト端の伸びは PC と同じ量だが、戻る速さは iPadOS のバウンスに従う。
  - Spotify・stats.fm とデスクトップ専用の項目は表示しない。

### 指での操作

| 操作 | 動き |
|---|---|
| プレーヤーバーを上へスワイプ（シークバーの上からでもよい）、またはカバーをタップ | イマーシブを開く |
| イマーシブを下へスワイプ | 指に付いて下がり、離した位置か速さで閉じる |
| プレーヤーバー・イマーシブのカバーを左右へスワイプ | 左で次の曲、右で前の曲 |
| 選択ピル（セグメント）・スイッチを押したまま左右へ | 選択が指に付いて動き、離した所に決まる |
| 曲やカードを長押し | メニュー |

iOS 18 以降は、`ScrollView` の中の `DragGesture(minimumDistance: 0)` がスクロールを止める。ボタンは `ButtonStyle` の `isPressed`、つまみ・スワイプ・並べ替えは縦スクロールに譲る UIKit の認識器（`ipad/App/Touch/`）で作り、`ScrollView` の中で距離 0 のドラッグは使わない。

## 再生

- ストリームの解決、範囲読み込み、デコード、シーク、クロスフェード、DSP/EQ、波形・テンポ解析、次の曲の先読みは PC 版と同じ Rust コア。出力は Core Audio。
- バックグラウンド再生、ロック画面とコントロールセンター（`MPRemoteCommandCenter` / `MPNowPlayingInfoCenter`）、割り込み復帰、イヤホン抜去時の一時停止、PC スピーカー受信との排他切替は `ipad/App/System/AudioController.swift` が担当する。
- 通信が切れた曲は 2・4・8・16 秒後に同じ位置から読み直す。再生できない曲は飛ばす。YouTube Music が拒否した場合は読み直さず、未ログインならログインを案内する（アクセス制御の回避はしない）。

## オフライン保存

サイドバーの「オフライン」、曲のメニューと行のバッジ、アルバム・プレイリスト・ポッドキャストの見出しのボタン、「設定 → オフライン」から使う。仕組みと形式は PC 版と同じ（[オフライン保存](youtube-music-integration.md#オフライン保存)）。

- 保存先は `Application Support/MaterialAudio/offline`。再取得できるので iCloud・PC のバックアップには含めない。
- 「Wi-Fi のみ」は既定でオン。モバイル通信に加え、インターネット共有と省データモードの間も待つ（`ipad/App/System/OfflineNetwork.swift`）。
- 画面を閉じたあとは、音楽の再生中ならダウンロードも続く。再生していなければ iOS が認める短い時間だけ続け、残りはアプリに戻ったときに再開する。

## オンデバイス AI（歌詞タイミング・読みがな・漢字表記チェック）

`ipad/timing`（`swiftify-lyric-timing`）は、PC 版補助プログラム `ai/src` のモジュールをコピー・改変せずそのまま `#[path]` で参照する Rust 静的ライブラリで、`spotify-core` の `--features capi,lyric-timing` により `libspotify_core.a` へ直接リンクされる（iPadOS では子プロセスを起動できないため同一プロセス内 FFI として実行）。

- **モデル**: 次の 2 つ。選定の理由と、対応しないモデルは[後述](#ipad-で動かすモデルの選定)。
  - `mikasa0231` Japanese HuBERT v4（日本語、INT8 量子化、121,989,701 バイト、Apache-2.0、リビジョン `1d6391f253afc3cb43c1acf527f3018bd8d01419`、SHA-256 `bd1e2e2459528f1c33be0e8fef98754334dbbad9c4403322667e2feca3b8c177`）。
  - `romara-labs` MMS 300M（ラテン文字、Q8 量子化、356,289,622 バイト、CC BY-NC 4.0 で**非営利利用のみ**、リビジョン `f515b917cf1f4f14d12a4768940cd8b4eb3e2119`、SHA-256 `bef3271b8f4496fd173da1d2392c4bc7d496e0245cf1e8700481f812795b4abe`）。「設定 → AI」でダウンロードし、「ラテン文字の歌詞に MMS 300M を使う」をオンにしたときだけ使う。行の時刻がすでに付いた歌詞の**補正専用**で、時刻のない歌詞や「一から付け直す」処理は PC に任せる。
- **取得と管理**: IPA にはモデルを同梱しない。「設定 → AI」（HuBERT は歌詞ツールからも）で、モデルごとに Hugging Face から取得でき、進捗表示・中断（Range 再開対応）・HTTPS リダイレクト検証・空き容量確認・ストリーミング SHA-256 検証・削除を備える。
- **機能**:
  - 単語単位の歌詞タイミング補正（RTen CPU 推論 + Lindera IPADIC + CMUDict、PC と同じ信頼度・境界判定・+10 ms 再確認）。
  - ふりがな（ルビ）・ローマ字の自動付与（Lindera IPADIC）。
  - 日本語歌詞の旧字体／簡体字などの漢字表記チェックと一括適用（OpenCC 字体表）。
  - モデルと辞書は、使わないまま 45 秒たつとメモリーから外す（PC の補助プログラムが終了する時間と同じ）。
  - 同時にメモリーへ置くモデルは 1 つだけ。MMS は PC 版と同じく 1 回ごとに外す。MMS を読み込む前には HuBERT を外し、iPadOS がこのアプリにまだ許すメモリー（`os_proc_available_memory`）が 900 MiB 未満なら、読み込まずにその旨を表示する。
  - ほかのアプリが前面にある間は、この iPad での自動補正を始めず、途中なら中止する（バックグラウンドで CPU を使い続けると iPadOS に再生ごと終了させられるおそれがあるため）。PC での補正と、手動で始めた補正は続ける。
  - 実行先の切替（**自動** / **この iPad** / **ペアリング済み PC**）。自動設定では、日本語の歌詞はオンデバイスモデルが準備済みなら iPad で処理する。ラテン文字だけの歌詞は、MMS をオンにしていて行の時刻があれば iPad で補正する。それ以外の歌詞と、モデルが未準備のときは、ペアリング済み PC（SA01）で処理する。モデルを勝手に取得することはない。

### iPad で動かすモデルの選定

PC 版が対応する 6 モデルを、M1・RAM 8 GB の iPad Air で音楽を再生しながら前面のアプリとして動かす前提で評価した（2026-12-24）。アプリごとのメモリー上限は Apple が公開しておらず、署名し直して入れる IPA では上限を引き上げる権限（increased-memory-limit）も当てにできない。

| モデル | 形式・容量 | ライセンス | 言語 | 実行方式 | iPad |
| --- | --- | --- | --- | --- | --- |
| Japanese HuBERT v4 | ONNX INT8、122 MB | Apache-2.0 | 日本語（英語混じり可） | RTen、CPU | **対応** |
| MMS 300M | ONNX Q8、356 MB | CC BY-NC 4.0 | ラテン文字、日本語のローマ字読み | RTen、CPU | **対応**（任意、補正専用） |
| w2v-BERT 2.0 Music Lyrics | FP16 の重み、1,163 MB | MIT | 全言語 | llama.cpp の ggml、GPU / CPU | 見送り |
| w2v-BERT + TIFA 1.0-ST | ONNX、147 MB（第 1 段階のモデルが別に必要） | CC BY-NC-SA 4.0 | 日本語歌唱 | 別プロセスの ONNX Runtime、CPU | 見送り |
| Hy-MT3 1.8B | GGUF Q4_K_M、1,348 MB | Apache-2.0 | 翻訳 | llama.cpp、GPU / CPU | 見送り |
| Hy-MT3 7B | GGUF Q4_K_M、5,146 MB | Apache-2.0 | 翻訳 | llama.cpp、GPU / CPU | 見送り |

見送った理由:

- **w2v-BERT**: 精度は最も良いが、下の測定では CPU 3 スレッドで曲の長さの約半分の時間がかかり、最大 955 MiB を使った。推論は `ai/src/ear.rs` が ggml 上に組んだ専用の計算グラフで、iPad のコアは ggml / llama.cpp を含まない。RTen は FP16 の定数を読み込み時に 32 ビットへ広げるため、同じ重みを RTen で動かすと重みだけで約 2.3 GB になる（RTen 0.28.0 のソースからの計算で、実測ではない）。全言語の歌詞は PC での補正（SA01）で扱う。
- **TIFA**: PC 版は `swiftify-tifa` という別プロセスで ONNX Runtime を動かし、その常駐メモリーを 1,400 MiB で制限している。iPadOS のアプリは子プロセスを起動できず、同じプロセスに入れるとこの隔離と制限が失われる。
- **Hy-MT3 1.8B**: PC の CPU 実行で常駐メモリーが約 1.9 GB（[AI 機能](ai-features.md)）。再生中のアプリに上乗せできる保証がない。llama.cpp も必要になる。
- **Hy-MT3 7B**: 重みだけで 5.1 GB あり、RAM 8 GB の端末で 1 つのアプリが使える量として見込めない。

測定（**Linux x86 の値で、iPad の値ではない**）: CachyOS、Core i7-13700H、CPU 3 スレッド、曲全体。[JamendoLyrics](https://huggingface.co/datasets/jamendolyrics/jamendolyrics/tree/de188c963fd4539bc769b3feb83582e5a9595e36) の 6 曲（英語 3、ドイツ語・スペイン語・フランス語各 1、180〜241 秒、計 262 行）と、その手動の時刻を使った。「補正」は、正しい行頭を 230 ms と 470 ms 交互に遅らせた時刻を与えた場合。HuBERT と MMS は `ipad/timing` の `times_a_song`、w2v-BERT は PC の補助プログラムで、英語 3 曲・140 行だけを測った。

| モデル | 時間 ÷ 曲の長さ | 最大 RSS | 補正: 行頭の平均誤差 / 最大 | 時刻なし: 平均誤差 / 最大 | 時刻なし: 1 秒超の行 |
| --- | ---: | ---: | ---: | ---: | ---: |
| HuBERT v4 | 0.06 | 314 MiB | 55 / 413 ms | 340 ms / 21.3 秒 | 12 / 262 |
| MMS 300M | 0.13〜0.14 | 704 MiB | 52 / 419 ms | 1,302 ms / 33.5 秒 | 37 / 262 |
| w2v-BERT（英語のみ） | 0.48〜0.53 | 955 MiB | 61 / 202 ms | 104 ms / 3.0 秒 | 2 / 140 |

- MMS は 241 秒の曲で約 31 秒。5 分の曲なら同じ条件で約 40 秒の計算になる。
- 時刻のない歌詞では、MMS は 6 曲すべてで 1 秒を超えて外れた行があった。英語の 1 曲は 26 行中 10 行が外れたまま曲全体の信頼度が 0.593 で、自動で採用する基準（0.5）を超える。このため iPad では補正だけに使う。
- 日本語用の HuBERT も、この 6 曲の補正では MMS と同程度だった。ただし PC 版の方針では日本語以外に自動で使わず、6 曲では方針を変える根拠に足りないため、iPad でも日本語だけに使う。
- **iPad 実機では未確認**: 処理時間、最大メモリー、発熱、再生中の音切れ、`os_proc_available_memory` の値。

## ログイン（Universal Links 修正・パスキー評価・PC 引き継ぎ）

設定の「アカウント」またはログイン画面から非永続 `WKWebView` で Google / YouTube Music のログインページを開く。ログイン完了後、PC 版が使うクッキー名（`SAPISID` / `__Secure-3PAPISID` / `LOGIN_INFO` 等）だけをこの端末限定のキーチェーン（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`）に保存し、WebView のデータは残さない。ログアウト時はキーチェーンとコアのセッションを消去し、再生中の YouTube Music 曲を一時停止する。

### Universal Links による YouTube Music アプリへの意図しない遷移の修正

iPad に YouTube Music 公式アプリが入っている環境で、ログイン途中に「次へ」を押すと iOS の Universal Links によって外部アプリへ飛ばされる問題を、**iOS 公開 SDK のみ**で修正した（`SignInFlow.swift`・`WebSignInSheet.swift`）。

- `WKNavigationDelegate.webView(_:decidePolicyFor:preferences:decisionHandler:)` で常に `.desktop` コンテンツモードを指定し、`WKUIDelegate.createWebViewWith` で `target="_blank"` / `window.open` を同一 `WKWebView` 内に取り込み、`allowsLinkPreview = false` を設定する。
- `SignInFlow.decideNavigation(...)` は非 Web スキーム（`youtubemusic://`、`youtube://`、`vnd.youtube://`、`googleapp://`、`intent://` 等）を遮断し、Universal Links 対象ホスト（`music.youtube.com`、`youtube.com`、`www.youtube.com`、`m.youtube.com`、`youtu.be`、ユーザー操作後の Google 遷移・ポップアップ・リンクタップ）への GET 遷移を `.cancel` してプログラム的 `WKWebView.load(request)` で再発行する。WebKit はプログラム的読み込みに `ShouldOpenExternalURLsPolicy::ShouldAllowExternalSchemesButNotAppLinks` を適用し、App Link を開くのは `ShouldAllow` のときだけなので（[`WebPageProxy.cpp`](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebPageProxy.cpp)、[`APINavigationAction.h`](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/APINavigationAction.h)）、POST 本文や 302 `Set-Cookie` 連鎖（`accounts.youtube.com/accounts/SetSID`）を壊さず、外部アプリの起動を防ぐ。リダイレクトの途中（`didCommit` 前）と POST は作り直さずに通す。

### ログイン直後に「期限切れ」になる問題

`WKWebView` の User-Agent は WebKit の名前だけで終わり、ブラウザーの名前がない。YouTube Music はこれに「対応していないブラウザー」のページを返し、そこにはログイン状態がないため、取り込んだばかりのセッションが期限切れと判定されていた。保存するセッションの User-Agent に、同じエンジンの Safari が名乗る版数（`Version/… Safari/…`）を補う。また、クッキーがそろった時点ではなく YouTube Music のページが届いてから（最長 6 秒待って）取り込む。

### `ASWebAuthenticationSession` に関する技術評価（パスキー対応の制約）

パスキー／WebAuthn に対応させる目的で `ASWebAuthenticationSession` の採用可否を検証した結果、次の 2 つの技術的制約により採用できないことを確認した。

1. **OS によるクッキー隔離**: `ASWebAuthenticationSession` は別プロセス（`SafariViewService`）で動作し、クッキーストアの読み出し API を一切持たない。InnerTube（`spotify-core`）が再生・ライブラリ操作に必須とする `SAPISID` / `__Secure-3PAPISID` 等のセッションクッキーをアプリへ取り出す手段が存在しない。
2. **コールバック URL の制限と OAuth 禁止方針**: `ASWebAuthenticationSession` がアプリに返せるのはカスタムスキーム／Associated Domains のリダイレクト URL のみである。Google の Web ログイン（`ServiceLogin`）は任意の `continue=` 先への遷移を拒否し、URL にクッキーを含めることもない。カスタムスキームコールバックを得るには Google Cloud OAuth クライアントが必要となるが、本プロジェクト方針（`AGENTS.md`）で禁止されており、OAuth トークンからは InnerTube の再生用クッキーも得られない。

**対処方針**: パスワードおよび通常の 2 段階認証は `WKWebView` 単体で完結する。パスキー（`/challenge/pk`・`/challenge/webauthn`）・ハードウェアセキュリティキー（`/challenge/sk`）・Google 側のアプリ内ブラウザ拒否に遭遇した場合は、`SignInFlow` が URL 変化を検知して即座に案内を出し、ワンタップで下記の **PC から暗号化引き継ぎ（SA01）** へ移行できる。

### ペアリング済み PC からのログイン引き継ぎ

iPad のアカウント設定で「PCから受け取る」、またはログイン画面で「PCのログインを使う」を選ぶと、PC の Material Audio に許可ダイアログが出る（ウィンドウを見ていないときはデスクトップ通知も出る）。PC で「許可」を押した場合だけ、ペアリング鍵を使った SA01 で暗号化して 1 回渡す。許可は毎回必要で、覚えさせることはできない。90 秒答えなければ拒否として扱う。先に PC 側で送信の準備をする操作はない。

確認中に通信が切れた場合は、受け取ったセッションをメモリーに保持したまま「再試行」で確認し直せる。確認に失敗したセッションはコアからも削除する。前方秘匿性がないため、後からペアリング鍵が漏れると記録済み通信を解読され得る点に留意し、自分の iPad との LAN 内通信にのみ使用する。

## 歌詞

ファイルは曲内の歌詞、YouTube Music の曲はサービスの歌詞を先に表示する。単語単位でなければ、PC 版と同じ 15 の外部歌詞サービス（設定で順序・有効／無効を変更可能、ローカルファイルは既定オフ）にも問い合わせる。LRC、Enhanced LRC、TTML、テキストを読み、手動編集・別候補検索・曲別遅延（±5000 ms）・歌詞内検索・ファイル添付に対応する。

## Last.fm

PC 版と iPad 版のどちらも、利用者自身の Last.fm アカウントへ再生を送れる（Scrobbling 2.0 API）。両方で同じアカウントに接続すると、再生履歴が Last.fm でまとまる。ローカルの統計と stats.fm はそのまま残る。

1. [Last.fm の API アカウント](https://www.last.fm/api/account/create)を無料で作る。コールバック URL は空でよい。アプリにもリポジトリにも共通のキーは入っていない。
2. 「設定 → アカウント → Last.fm」に API キーと共有シークレットを貼り付けて保存する。
3. 「Last.fmに接続」を押し、開いたブラウザで許可する。アプリは許可されたことを自分で確かめる（最長 15 分）。

- **保存先**: キー、共有シークレット、セッションは、PC ではシステムのキーリング（libsecret の `org.swiftify.LastFm`）、iPad ではキーチェーン（この端末のみ）。設定ファイル、ログ、エラー表示には出さない。
- **送る条件**: 30 秒を超える曲を、半分または 4 分（早い方）聴いたとき。聴いた時間は再生していた実時間で、シークでは増えない。YouTube Music とローカルファイルが対象で、アーティストのタグがないファイルは送らない。履歴の一時停止中は送らない。再生中の曲（Now Playing）は 2 秒聴いた時点で送る。
- **PC スピーカーとして使う間**: PC だけが送り、iPad は送らない。
- **オフライン**: 送れなかった再生はアプリのデータフォルダーの `lastfm-queue.json`（曲名と時刻だけ、最大 5,000 件）に残し、つながったら 50 件ずつ送る。間隔は 30 秒から 30 分まで延ばし、Last.fm が待つよう求めた時間に従う。セッションが無効になったときは保管したまま再接続を求める。
- **統計**: 統計画面の下に、累計、期間別（7日間〜全期間）の上位の曲・アーティスト・アルバム、最近の再生を表示する。
- **実装**: 通信、署名、保存、再送は `spotify-core/src/lastfm.rs` で共通。聴いた時間の計測と鍵の保管だけを各アプリ（`src/stats/LastFm.cpp`、`ipad/Sources/MaterialAudioCore/LastFm.swift`）が持つ。認証は公式の認証仕様にあるトークン方式（`auth.getToken` → ブラウザで許可 → `auth.getSession`）。

## SideStore で入れる

GitHub Actions の [`ipad-app.yml`](../.github/workflows/ipad-app.yml) の成果物 `MaterialAudio-ipad-arm64-unsigned` を取得し、中の `MaterialAudio.ipa` を SideStore に渡す。受信専用アプリ（`org.swiftify.receiver`）とは別のアプリ（`org.swiftify.materialaudio`）として入る。無料の Apple ID では同時に入れられるアプリの数に限りがある。受信アプリに保存したペアリングは引き継がれないため、このアプリでもう一度ペアリングする。

## PC で歌詞タイミングを補正する（SA01）

1. PC の「設定 → 再生 → iPad をスピーカーにする」でペアリングし、PC 側で「ペアリングを保存」する。iPad 側は設定の「PC 連携」から QR コードを読み取るか手動入力してペアリングを保存する。
2. PC の「設定 → AI」で同期モデルを入れておく。
3. iPad の「設定 → AI」で実行先を「自動」または「ペアリング済み PC」にし、歌詞ツールからタイミング補正を実行する。
4. PC に出る許可ダイアログで「今回だけ許可」か「常に許可」を選ぶ。「常に許可」は歌詞タイミングだけに効き、「設定 → 再生」の「歌詞タイミングの依頼は確認せずに許可」でいつでも取り消せる。ペアリングを作り直すか削除すると取り消される。

### PC の待ち受けと許可

PC は**ペアリングを保存してある間だけ**、保存したスピーカーのポートの次の番号（既定 **24864/tcp**）で iPad からの依頼を待つ。「設定 → 再生」の「ペアリング済みiPadからの依頼を受け付ける」でオフにできる。ペアリングがなければ何も開かない。

- ペアリング鍵による相互認証（下記）が終わるまで、画面には何も出さない。鍵を持たない相手は許可ダイアログを出せない。
- 依頼は同時に 1 件。拒否した後は、同じ種類の依頼を画面に出さずに断る（ログインは 30 秒、歌詞タイミングは 10 分）。1 分間に 3 回取り下げた場合も拒否として扱う。
- 許可するまでは、ログインの有無もモデルの有無も答えない。
- 古い版の iPad アプリからの依頼も同じように許可を求める（iPad 側の制限時間が短いので、その間に答える必要がある）。

ファイアウォールは自動では変更しない。iPad に「24864/tcp に接続できない」と出るときは、PC のファイアウォールで iPad からこのポートへの通信を許可する（例: `sudo ufw allow from <iPad の IP> to any port 24864 proto tcp`）。

音声は再生している曲を iPad のコアがデコードしたもの（16 kHz モノラル、最長 15 分）を送る。PC は受け取った音声と歌詞を本体と同じ判定（[AI 機能](ai-features.md)）にかけ、信頼できない結果は返さず PC には何も保存しない。

### 通信（SA01）

スピーカーと同じ招待の 128 bit の鍵を使う。PC が `SA01` と 16 バイトの乱数を送り、iPad は 16 バイトの乱数と `HMAC-SHA256(鍵, "ai-client" ‖ hello ‖ nonce)` を返す。PC も `"ai-server"` で自分を証明する。以後は方向ごとの鍵 `HMAC(鍵, "ai-c2s" / "ai-s2c" ‖ hello ‖ nonce)` で AES-256-GCM のレコードを送る（4 バイトの長さ、nonce は連番）。本文の先頭は `J`（JSON）か `P`（16 kHz モノラル 16 bit の音声）。レコードは 96 KiB、音声は 15 分まで。同時に受けるのは 1 件で、切断や中止で PC の推論も止まる。依頼に `"approval": true` があると、PC は人の答えを待つ間に `{"type":"approval"}` を 1 度返す（iPad はこれで「PC で許可してください」と表示する）。拒否は `"reason":"denied"`。前方秘匿性はない。

## 開発

```sh
tools/ipad-loopback.sh                 # コアを capi,lyric-timing でビルドし、SA01 ループバック含む全 Swift テストを実行
python3 -I ipad/check_strings.py       # 日本語翻訳漏れ・未使用キー・直書き UI 文字列の検証
python3 ipad/generate_xcodeproj.py     # ファイル追加・削除後に MaterialAudio.xcodeproj を再生成（--check で差分検証）
python3 ipad/tools/parity.py           # PC 版 QML 184 ファイルとの値・ロール・シンボル・図形・文字列の 1:1 比較
python3 ipad/fetch_fonts.py            # CMakeLists.txt 固定 SHA-256 でフォントを ipad/App/Fonts/ へ取得
python3 -B receiver/test_package_ipa.py # IPA パッケージ検証の単体テスト
```

`swift test --package-path ipad` だけを実行する場合は、先に `AWS_LC_SYS_USE_SYSTEM=0 cargo build --release --no-default-features --features capi,lyric-timing` を `spotify-core/` で実行する（ライブラリを作り直したら `ipad/.build` のテスト再リンクが必要）。`SWIFTIFY_LIVE_YOUTUBE=1` を付けると、未ログインで実際の YouTube Music に問い合わせる試験も実行する。

画面（SwiftUI）のビルドと iOS 向け Rust クロスコンパイルは macOS が必要で、CI（`.github/workflows/ipad-app.yml`）が自動検証と unsigned IPA 生成を行う。CI は iPad シミュレーターで次の試験も実行する。

- `ipad/AppTests`: アプリの中で動く単体試験。歌詞の描画（改行、ルビ、ローマ字、単語のハイライト）を画素で確かめ、背景を PC のシェーダーの画像と比べ、リスト端の伸びを確かめる。
- `ipad/AppUITests`: 指の操作を再現する試験。行の上からのスクロール、選択ピルのドラッグ、イマーシブの開閉など。Debug 版だけにある作り物の曲（`App/Debug/DemoLibrary.swift`、環境変数 `MATERIAL_AUDIO_DEMO`）と作り物の配信サービス（`App/Debug/DemoAccount.swift`、`MATERIAL_AUDIO_DEMO_ACCOUNT`）を使い、ネットワークやアカウントは使わない。撮った画面は成果物 `MaterialAudio-ipad-test-pictures` に入る。
