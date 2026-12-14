# 「Swiftify」の残存箇所の調査と移行（2026-12-14）

`git grep -i swiftify`（`third_party/` を除く）は約3,100行ありました。大半は
内部識別子とライセンスヘッダーです。分類は次の4種類です。

- **表示**：利用者に見える文言。Material Audio に変更します。
- **保存先**：設定・データ・キャッシュ・ログの場所。安全にコピーして移行します。
- **互換**：既存のインストール、他アプリ、Spotify 有効版との互換性のため維持します。
- **出典**：上流の著作権表示、ライセンス、来歴です。維持します。

[ブランディングと移行の方針](branding-migration-ja.md)も参照してください。

## 表示（今回変更）

| 箇所 | 変更前 → 変更後 |
|---|---|
| `PlaybackController.cpp` の歌詞ファイル読み込みエラー | 「…no lyrics Swiftify can read…」→ Material Audio（ja/de/ru の訳も変更） |
| ru 訳「Soloist isn't paired…」 | 原文にない「в Swiftify」→「здесь」 |
| 設定 → 情報（`AboutPage.qml`） | 「developed by addenator…」→ 開発者 kazaminosuke。ソースコードへのリンクと、上流 Swiftify（shred0s、addenator と貢献者、GPL-3.0-or-later）へのクレジットを追加 |
| `main.cpp` の既存インスタンスへの接続失敗メッセージ、ログ開始行 | Swiftify → Material Audio |
| キーリング項目のラベル（YouTube Music、iPad ペアリング） | Material Audio …（検索に使う属性は変更なし。次回保存時から反映） |
| `qt.NOTICE`、`build-provenance.txt` の製品名 | Material Audio |
| CachyOS の `install.sh`／`uninstall.sh`／README の保存先の説明 | 新旧両方のパスを記載 |

## 保存先（今回移行）

すべて `src/app/Paths.cpp` で決定します。新しい名前は `material-audio` です
（`paths::kStorageName`）。

| 種類 | 旧（Linux） | 新（Linux） |
|---|---|---|
| 設定 | `~/.config/Swiftify/Swiftify.ini` | `~/.config/material-audio/material-audio.ini` |
| データ（履歴、自作歌詞、プレイリスト、AI モデル、Soloist） | `~/.local/share/Swiftify/` | `~/.local/share/material-audio/` |
| ログ | `<データ>/logs/swiftify.log` | `<データ>/logs/material-audio.log` |
| キャッシュ（歌詞、アートワーク、曲、波形） | `~/.cache/Swiftify/` | `~/.cache/material-audio/` |

Windows の設定は `%APPDATA%`、データは `%LOCALAPPDATA%` の下です。macOS では
`~/Library/Application Support` などを使います。フォルダー名は同じ規則で決まり、
設定ファイルの場所は `QSettings` が決めます。`PlaybackController` が保存先を
直書きしていた2箇所（自作歌詞）も `paths::dataDirectory()` に統一しました。

### 移行の動作

1. 起動して単一インスタンスの確認が済んだ後、`Settings` を作る前に
   `paths::migrateLegacyStorage()` を1回呼びます。旧 Swiftify が起動中なら、
   新しいプロセスはコマンドを渡して終了します。旧版が書き込み中のデータを
   途中の状態でコピーすることはありません。
2. 設定・データ・キャッシュのそれぞれについて、新しい場所がなく旧い場所だけが
   ある場合に限り処理します。旧フォルダーを隣の隠しフォルダー
   （`.material-audio-migration-…`）へ丸ごとコピーし、完了後に1回の rename で
   新しい名前にします。設定はコピー内でファイル名も変えます。
3. 旧フォルダーは読むだけで変更しません。新しい場所がすでにあれば
   上書きしません（rename も置き換えをしません）。
4. 失敗した場合は途中のコピーを消し、その回は旧い場所を使い続けます。
   次回の起動で再試行します。空き容量が足りない（容量＋64 MiB 未満）場合、
   読めないファイルがある場合などが該当します。クラッシュで残った
   作業フォルダーは次回に削除します。
5. 結果はカテゴリ `swiftify.paths` で記録します。ログ機能を有効にしている
   場合は、ログファイルに残ります。
6. 保存先を返す関数は「新しい場所があればそれ、なければ旧い場所があればそれ」を
   返します。そのため、移行前や移行失敗時に空の新フォルダーができて旧データを
   隠すことはありません。ログはその回の開始時点の場所に書き続けます。

コピーではシンボリックリンクをリンクのまま再作成します。ソケットとパイプは
コピーしません。権限と更新日時は保持します。

## 互換（維持）

| 識別子 | 理由 |
|---|---|
| Spotify のキーチェーン `dev.addenator.Swiftify.spotify`（mac 開発版 `….qt-development`） | Apple 版アプリと同じ項目を共有しています。改名すると再ログインが必要になり、リフレッシュトークンの二重使用で失効する恐れがあります。Spotify 有効版のログインを守るため変更しません |
| Secret Service の `org.swiftify.YouTubeMusic`（`application=swiftify`）、`org.swiftify.TabletSpeaker` | libsecret はスキーマ名と属性で検索します。変えると YouTube Music の接続と iPad のペアリングが失われます（表示ラベルのみ変更） |
| 実行ファイル `swiftify`／`swiftify.exe`、`swiftify-ai`、`swiftify-tifa`、`~/.local/opt/swiftify`、`share/swiftify`、`lib/libexec/swiftify` | ランチャー、ショートカット、利用者のキーバインド（`swiftify --play-pause` など）、AI 補助の探索パスが参照しています |
| `swiftify.desktop`、Wayland の app id、`StartupWMClass`、`X-Swiftify-Install` | ピン、ウィンドウルール、MPRIS の DesktopEntry、インストーラーの管理印です |
| MPRIS `org.mpris.MediaPlayer2.swiftify`、`/dev/addenator/swiftify/…` | メディアキー設定やスクリプトのプレイヤー名です。表示名（Identity）はすでに Material Audio です |
| `QGuiApplication::applicationName` = `Swiftify`、単一インスタンスのソケット `swiftify-<hash>` | 起動中の旧版を見つけて二重起動や移行中の書き込みを防ぎます。ソケットの代替置き場もこの名前で決まります |
| Windows AppUserModelID `dev.addenator.Swiftify.Qt`、macOS／iOS のバンドル ID、`org.swiftify.receiver` | ピンの維持、上書き更新、Keychain の共有のためです（branding-migration-ja.md） |
| PipeWire の `node.name=Swiftify`、アイコン名 `swiftify`、`swiftify_soloist` シンク、通知カテゴリ `x-swiftify.song` | 利用者の WirePlumber ルールや通知設定が参照している可能性があります |
| 環境変数 `SWIFTIFY_LOG`、`SWIFTIFY_ENABLE_SPOTIFY` など | 文書化されたコマンドラインの約束です。別名の追加は今後の候補です |
| 曲の隣に置く `.swiftify.ttml` と `urn:swiftify:lyrics` | 既存の AI 補正済み歌詞ファイルの読み込み形式です |
| Rust の `~/.cache/swiftify/youtube-player` | 再生成できるキャッシュです。新キャッシュの下へ移すと、移行に失敗した回に Rust が新フォルダーを作り、次回の移行を止めてしまうため移しません |
| C++ の名前空間 `swiftify::`、マクロ `SWIFTIFY_*`、ログカテゴリ `swiftify.*`、QML モジュール `Swiftify`、C ABI `swiftify_core_*`、Rust クレート `swiftify-native-audio` など、CMake ターゲット、スレッド名・一時ファイル名 | 利用者には見えません。改名すると変更が大きく、並行作業や Swift 版との共有ヘッダーを壊します |
| パッケージ名（tarball、`swiftify.spec`、PKGBUILD） | パッケージマネージャーの更新経路を保つためです |
| HTTP の User-Agent `Swiftify`（`src/library/ArtistInfo.cpp`、`src/ai/AiModels.cpp`） | 今回の担当外のファイルです。変更しても互換性に影響しないため、今後の候補です |

## 出典（維持）

- 各ソースのヘッダー「Swiftify, a spotify player for desktop / Copyright (C) 2026 shred0s」と GPL の告知
- README の「Authors and license」、`docs/third-party-code.md`、`docs/history/`
- 生成物の `packaging/licenses/*-crates.LICENSE`（`about.hbs` から再生成）、`opencc.LICENSE` の改変記録

## 未確認・残作業

- Windows・macOS での実機の移行と、大きな AI モデル（数 GB）のコピー時間。
  コピー中は起動を待たせます。
- 旧 Swiftify に戻した場合、旧フォルダーは移行時点の状態のままです。
  その後に新しい版で変更した内容は旧フォルダーに反映されません。
- 以前の `QSettings` が読んでいたシステム全体・組織単位の予備ファイル
  （`/etc/xdg/Swiftify/Swiftify.ini` など）は読まなくなりました。
- ライブラリの索引などが旧フォルダーの絶対パスを保存している場合、
  そのパスは旧フォルダーを指したままです。旧フォルダーは残るため動作しますが、
  旧フォルダーを削除する前に確認が必要です。
