# iPad 版 Material Audio

`ipad/` の SwiftUI アプリ（iPadOS 17 以降）。PC 版 Material Audio の Material 3 Expressive UI を 1:1 で再現しつつ、PC 版と同じ Rust の `spotify-core`（およびオンデバイス歌詞タイミング `ipad/timing`）を静的ライブラリとしてリンクし、YouTube Music の閲覧・再生、ローカルファイルの取り込み・タグ編集・再生、オンデバイスでの日本語歌詞タイミング補正・ふりがな／ローマ字・漢字表記チェックを iPad 単体で完結させる。

PC との連携（いずれも任意、PC なしでも単体で動作）は次の 3 つ。

- **PC スピーカー**: 既存の [Material Audio Receiver](../receiver/README.md) と同じコードをアプリの 1 つの画面（`SpeakerHost` / `SpeakerDialog`）として統合。ローカル再生と PC スピーカー受信は排他制御。
- **ログインの暗号化引き継ぎ**: パスキー・ハードウェアキー等でアプリ内ログインが通らない場合、ペアリング済み PC に SA01 で頼み、PC の画面で許可された 1 回だけセッションを受け取る。
- **PC での歌詞タイミング補正（SA01）**: PC の画面で許可されると、PC の AI モデル（全言語・GPU 含む）で推定し、結果だけを受け取る。

## PC 版 1:1 UI と画面構成

- **デザインシステム・コンポーネント・モーション**: PC 版の `qml/`（全 184 ファイル）と同じトークン・配色（`third_party/material-color-utilities` による 49+47 ロール、16 テーマ＋アートワーク連動配色）、37 種類の Material 3 図形（`rounded-polygon-qmljs` 移植）、Google Sans Flex・Material Symbols Rounded フォント、ばねモーション、波形シークバー、48 バンドスペクトラムを iPad 向けに忠実に再現（Safe Area のクリップ防止のみ調整）。
- **ブラウズ・ライブラリ**: ホーム、検索（インクリメンタル検索・候補・履歴・YouTube Music URL 認識）、アルバム・アーティスト（Wikidata/Wikipedia/Wikimedia Commons アーティスト情報対応）・プレイリスト、高評価・保存済み楽曲、再生履歴・履歴の一時停止、ローカルファイル（ソース管理・タグ編集・カバー設定）、スマートプレイリスト（12 項目ルール・6 テンプレート）、ローカル統計（期間切替・時間帯・曜日・年間ヒートマップ・CSV エクスポート）。
- **プレーヤー・イマーシブ表示**: フローティングプレーヤーバー、サイドパネル（歌詞・キュー）、全画面イマーシブプレーヤー（`LiquidBackdrop`、ダーク配色自動適用、手動優先キューとドラッグ並び替え、A-B ループ、クロスフェード／Automix、スリープタイマー、10 バンド EQ・AutoEq/Equalizer APO パラメトリック EQ・速度／ピッチ・クロスフィード・カラオケボーカル抑制、曲・コレクション別の再生プロファイル）。
- **設定**: PC 版と同じ構成（外観・言語・アイコン切替・再生・サウンド・プレーヤー・歌詞・AI・ライブラリ・プライバシー・アカウント・PC 連携・アプリ情報）＋横断検索。
- **PC 版と意図して変えている点**: リスト端の伸びは iPadOS 標準のバウンス（iOS 17 の SwiftUI では引き量を取得できない）、ダイアログは外側のタップでも閉じる、サブメニューは同じメニュー内で切り替わる、キューの長押しは並べ替えの開始（メニューは「その他」から開く）。Spotify・stats.fm とデスクトップ専用の項目は表示しない。

## 再生

- ストリームの解決、範囲読み込み、デコード、シーク、クロスフェード、DSP/EQ、波形・テンポ解析、次の曲の先読みは PC 版と同じ Rust コア。出力は Core Audio。
- バックグラウンド再生、ロック画面とコントロールセンター（`MPRemoteCommandCenter` / `MPNowPlayingInfoCenter`）、割り込み復帰、イヤホン抜去時の一時停止、PC スピーカー受信との排他切替は `ipad/App/System/AudioController.swift` が担当する。
- 通信が切れた曲は 2・4・8・16 秒後に同じ位置から読み直す。再生できない曲は飛ばす。YouTube Music が拒否した場合は読み直さず、未ログインならログインを案内する（アクセス制御の回避はしない）。

## オンデバイス AI（日本語歌詞タイミング・読みがな・漢字表記チェック）

`ipad/timing`（`swiftify-lyric-timing`）は、PC 版補助プログラム `ai/src` のモジュールをコピー・改変せずそのまま `#[path]` で参照する Rust 静的ライブラリで、`spotify-core` の `--features capi,lyric-timing` により `libspotify_core.a` へ直接リンクされる（iPadOS では子プロセスを起動できないため同一プロセス内 FFI として実行）。

- **モデル**: `mikasa0231` Japanese HuBERT v4（INT8 量子化、121,989,701 バイト、Apache-2.0、リビジョン `1d6391f253afc3cb43c1acf527f3018bd8d01419`、SHA-256 `bd1e2e2459528f1c33be0e8fef98754334dbbad9c4403322667e2feca3b8c177`）。
- **取得と管理**: IPA にはモデルを同梱しない。「設定 → AI」または歌詞ツールからワンタップで Hugging Face から取得でき、進捗表示・中断（Range 再開対応）・HTTPS リダイレクト検証・空き容量確認・ストリーミング SHA-256 検証・削除を備える。
- **機能**:
  - 単語単位の歌詞タイミング補正（RTen CPU 推論 + Lindera IPADIC + CMUDict、PC と同じ信頼度・境界判定・+10 ms 再確認）。
  - ふりがな（ルビ）・ローマ字の自動付与（Lindera IPADIC）。
  - 日本語歌詞の旧字体／簡体字などの漢字表記チェックと一括適用（OpenCC 字体表）。
  - モデルと辞書は、使わないまま 45 秒たつとメモリーから外す（PC の補助プログラムが終了する時間と同じ）。
  - ほかのアプリが前面にある間は、この iPad での自動補正を始めず、途中なら中止する（バックグラウンドで CPU を使い続けると iPadOS に再生ごと終了させられるおそれがあるため）。PC での補正と、手動で始めた補正は続ける。
  - 実行先の切替（**自動** / **この iPad** / **ペアリング済み PC**）。自動設定では、日本語の歌詞はオンデバイスモデルが準備済みなら iPad で処理する。モデルが未準備のときと日本語以外の歌詞は、ペアリング済み PC（SA01）で処理する。モデルを勝手に取得することはない。

## ログイン（Universal Links 修正・パスキー評価・PC 引き継ぎ）

設定の「アカウント」またはログイン画面から非永続 `WKWebView` で Google / YouTube Music のログインページを開く。ログイン完了後、PC 版が使うクッキー名（`SAPISID` / `__Secure-3PAPISID` / `LOGIN_INFO` 等）だけをこの端末限定のキーチェーン（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`）に保存し、WebView のデータは残さない。ログアウト時はキーチェーンとコアのセッションを消去し、再生中の YouTube Music 曲を一時停止する。

### Universal Links による YouTube Music アプリへの意図しない遷移の修正

iPad に YouTube Music 公式アプリが入っている環境で、ログイン途中に「次へ」を押すと iOS の Universal Links によって外部アプリへ飛ばされる問題を、**iOS 公開 SDK のみ**で修正した（`SignInFlow.swift`・`WebSignInSheet.swift`）。

- `WKNavigationDelegate.webView(_:decidePolicyFor:preferences:decisionHandler:)` で常に `.desktop` コンテンツモードを指定し、`WKUIDelegate.createWebViewWith` で `target="_blank"` / `window.open` を同一 `WKWebView` 内に取り込み、`allowsLinkPreview = false` を設定する。
- `SignInFlow.decideNavigation(...)` は非 Web スキーム（`youtubemusic://`、`youtube://`、`vnd.youtube://`、`googleapp://`、`intent://` 等）を遮断し、Universal Links 対象ホスト（`music.youtube.com`、`youtube.com`、`www.youtube.com`、`m.youtube.com`、`youtu.be`、ユーザー操作後の Google 遷移・ポップアップ・リンクタップ）への GET 遷移を `.cancel` してプログラム的 `WKWebView.load(request)` で再発行する。WebKit はプログラム的読み込みに `ShouldOpenExternalURLsPolicy::ShouldAllowExternalSchemesButNotAppLinks` を適用し、App Link を開くのは `ShouldAllow` のときだけなので（[`WebPageProxy.cpp`](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebPageProxy.cpp)、[`APINavigationAction.h`](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/APINavigationAction.h)）、POST 本文や 302 `Set-Cookie` 連鎖（`accounts.youtube.com/accounts/SetSID`）を壊さず、User-Agent 偽装も使わずに外部アプリ起動を防ぐ。リダイレクトの途中（`didCommit` 前）と POST は作り直さずに通す。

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

画面（SwiftUI）のビルドと iOS 向け Rust クロスコンパイルは macOS が必要で、CI（`.github/workflows/ipad-app.yml`）が自動検証と unsigned IPA 生成を行う。
