# Material Audio への移行とアイコン

- 製品の表示名：**Material Audio**。受信アプリの表示名：**Material Audio Receiver**。
- 既定：**第5稿 I04「盤ののぞくジャケット」ライト版**。
- 代替：**第4稿 08 ダーク版「盤のパルス」**。
- どちらも手動で選ぶデザインです。アプリやOSのライト・ダークモードとは連動しません。
- 上の名称は制作時の稿の呼び名です。デスクトップ版の設定画面は名称を出さず、
  アイコン画像そのものを並べて選びます（既定の側にだけ「既定」と表示）。

## Linux

通常のインストールでは **設定 → 外観 → アプリアイコン** でアイコン画像を選んで切り替えます。
Qtアプリ内とユーザーが使う起動項目を更新します。Waylandではウィンドウの
アイコンではなく、コンポジターやランチャーがアプリIDに対応する
`swiftify.desktop` を探します。既存のWaylandのウィンドウルール、MPRISの
デスクトップID、ピンを保つため、このファイル名と起動IDは変更しません。

インストール時は hicolor に `material-audio` と `material-audio-alternate` を
異なる名前で登録します（16、24、32、48、64、128、256、512 px）。
Linuxの画像は両方ともスクワークルの輪郭で、四隅は透過です。ランチャーによる
自動トリミングは不要です。Windows・macOS・iPad向けの元画像は変更しません。
旧参照用の `swiftify.png` も新しい既定図柄を使います。切替ではシステム領域に
書かず、ユーザーの `$XDG_DATA_HOME/applications/swiftify.desktop`
（通常 `~/.local/share/applications/swiftify.desktop`）だけを扱います。

- **CachyOS向けパッケージ／CIのLinux tarball**：展開先の `./install.sh` でユーザー導入を更新できます。インストーラーが管理する起動項目の
  `Icon=` を変更。次の更新時にも選択を保ちます。`XDG_DATA_HOME` を使用可。
- **Arch / RPM / 標準のシステム導入**：同じデスクトップIDでユーザー側に
  上書き項目を作ります。初期アイコンに戻すと、変更していない生成項目は解除し、
  ユーザー編集がある項目は保全します。
- **カスタム起動項目・展開したbinから直接実行・外部パッケージ管理**：既存項目を勝手に
  置き換えません。設定画面に「アプリ内のみ」と表示します。手動で登録する
  場合は同じIDを使い、インストールしたPNGへの絶対パスを `Icon=` に指定できます。
  Snap、Flatpak、別形式AppImageの配布パイプラインはこのリポジトリにありません。
  CIが使うlinuxdeployのAppImageはビルドツールで、配布本体はtarballです。

切替で使うアイコン名自体が異なるので、OS全体のアイコンキャッシュを削除する
必要はありません。インストーラーは利用可能なら `gtk-update-icon-cache` と
`update-desktop-database` を実行します。後者は主にMIME登録用であり、ランチャー
再表示の保証ではありません。すぐに変わらなければランチャーを閉じて開き直し、
古い名前・画像を保持した固定項目だけ必要に応じて固定し直してください。

別ランチャーを二つ並べる方法は、検索に重複表示され、Waylandのタスクとの
紐付けやピンが分かれる場合があるので通常は採用しません。

### Linux の保存先と旧版への戻し方

インストーラーではなく、起動中のアプリが単一起動を確認したあとに一度だけ
移行します。以下のデータの基準は `$XDG_DATA_HOME`（通常 `~/.local/share`）です。

| 内容 | 保存先と理由 |
|---|---|
| アプリに取り込んだ歌詞と保存済み補正 | `material-audio/lyrics/`。旧版の `Swiftify/lyrics/` をファイル名ごと引き継ぎます。YouTube Music は動画 ID、ローカル曲は従来の URI から計算した識別子で参照します。曲の隣にある歌詞は動かしません。 |
| スマートプレイリストの定義 | `material-audio/smart-playlists.json`。プレイリスト ID・条件・並び順を保ち、曲は従来と同じライブラリや履歴から選び直します。 |
| ローカルファイルの索引、プレイリスト、曲の実体、カバー、履歴 | 引き続き `Swiftify/`。プレイリストの曲の絶対パスが URI の一部です。フォルダーごと別名でコピーするだけでは、曲が再登録され、履歴・歌詞・再開位置との対応が切れます。 |
| AI モデル、Soloist、ログ、キャッシュ | `Swiftify/` と `$XDG_CACHE_HOME/Swiftify/`（通常 `~/.cache/Swiftify`）のまま。大容量モデルの複製と、保存済みアートワーク参照の変更を避けます。 |
| 設定、認証 | `$XDG_CONFIG_HOME/Swiftify/Swiftify.ini`（通常 `~/.config/Swiftify/Swiftify.ini`）と組織・システム既定を維持。キーリングの項目や iPad ペアリングはコピーしません。 |

移行する2種類のデータだけを、所有者専用の作業フォルダーに2組コピーして
内容を照合し、まず `.material-audio-backup-v1/` に退避、その後
`material-audio/` に公開します。旧ファイルは変更しません。既存の移行先が
空でも、正規の識別情報がなければ上書きしません。読めないファイル、リンク、
想定外のサブフォルダーや容量不足などで移行できなければ、旧保存先を使い、
アプリ内に警告を表示します。別の試験版が作った新フォルダーを自動統合する
こともありません。歌詞を外したときに旧コピーを引き直すことはありません。

**旧版へ戻すとき**は、まずアプリを完全に終了し、両方のデータフォルダーと
設定ファイルを別の場所に保存してください。旧版は旧歌詞と旧定義を使います。
移行後の編集を旧版でも使う場合は、退避した新しい `lyrics/` と
`smart-playlists.json` の差分を確認し、必要なものだけを旧保存先に反映します。
削除した歌詞まで戻さないよう注意してください。移行時点の2種類のデータは
`.material-audio-backup-v1/` から復元できます。これは全設定のバックアップ
ではありません。

新版を再度起動したとき、旧歌詞・旧定義の一覧やファイル属性が移行時と
異なる場合、またはバックアップの識別情報を確認できない場合は警告し、
新しい保存先を使います。バックアップの内容は作成時に照合しますが、
以後の手動変更までは監視しません。旧版での編集は自動統合しません。

## Windows

現行配布はZIPで、MSI/MSIXの移行は対象外です。起動ファイル名 `swiftify.exe` と
AppUserModelID `dev.addenator.Swiftify.Qt` を維持します。
実行ファイルには既定のICOを埋め込みます。アプリの「外観」で選んだデザインは
Qtのウィンドウとトレイ等に使いますが、ExplorerのEXE表示や既存のピンは
その設定だけでは変更できません。

新しいStartメニューの起動項目はZIPの `bin` にある
`material-audio-shortcut.exe --alternate`、既定に戻すには `--default`。
ユーザーが明示して実行した場合だけ作成・更新します。既存のピンを無断で
書き換えません。古いピンが変わらなければ新規の起動項目から固定し直します。

## iPad / iOS受信アプリ

受信アプリはXcodeのアセットカタログに両方を登録し、アプリ内の
「アプリアイコン」からiPadOSに変更を依頼します。明示選択時のみで、
システムの確認表示が出る場合があります。Swift Playgrounds版は代替アイコンの
設定を持たず、対応するのはXcodeから生成するIPA版です。

`org.swiftify.receiver`、Keychainのサービス名、ペアリング通信と保存形式を
変更しません。SideStoreでは**同じ署名チーム・同じ実効バンドルIDのまま上書き**
してください。別アプリとして再署名した場合は設定やKeychainへのアクセスを
共有できないため、ペアリングの再登録が必要なことがあります。旧版を消す前に
上書きを確認してください。

## macOSと既存データ

macOSの配布バンドルも表示名と既定アイコンを変更します。
この変更ではmacOSのDockアイコンの手動切替は提供しません。既存バンドルを
置き換えられるようファイル名とバンドルIDは維持します。

設定・ライブラリ・キャッシュ・キーリング・MPRIS・ビルドの内部識別子と、
`swiftify` コマンドをそのまま使います。設定ファイルを改名したり、
ログインを移し替えたりする処理はありません。既存パッケージへの上書きで
旧データを使用し続けます。RPMの仕様変更はファイル一覧までで、
ディストリビューション固有のRPM生成・更新実機での検証とは別です。

## 仕様資料

- [freedesktop.org: Desktop Entry](https://specifications.freedesktop.org/desktop-entry/latest-single/)
- [freedesktop.org: Icon Theme](https://specifications.freedesktop.org/icon-theme/latest/)
- [Microsoft: AppUserModelID](https://learn.microsoft.com/windows/win32/shell/appids)
- [Microsoft: IShellLinkW::SetIconLocation](https://learn.microsoft.com/windows/win32/api/shobjidl_core/nf-shobjidl_core-ishelllinkw-seticonlocation)
- [Apple: Alternate app icons](https://developer.apple.com/documentation/xcode/configuring-your-app-to-use-alternate-app-icons)
