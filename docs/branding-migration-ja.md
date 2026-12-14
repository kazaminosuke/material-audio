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

キーリング・MPRIS・ビルドの内部識別子と、`swiftify` コマンドをそのまま使います。
ログインを移し替える処理はありません（キーリングの項目名は従来どおり）。
設定・データ（ログを含む）・キャッシュの保存先は Material Audio の名前
（`material-audio`）に変わり、初回起動時に Swiftify の保存先から一度だけ
コピーします。元のフォルダーは変更せずに残します。詳細と、変更しなかった
識別子の理由は [rename-survey-ja.md](rename-survey-ja.md) にあります。RPMの仕様変更はファイル一覧までで、
ディストリビューション固有のRPM生成・更新実機での検証とは別です。

## 仕様資料

- [freedesktop.org: Desktop Entry](https://specifications.freedesktop.org/desktop-entry/latest-single/)
- [freedesktop.org: Icon Theme](https://specifications.freedesktop.org/icon-theme/latest/)
- [Microsoft: AppUserModelID](https://learn.microsoft.com/windows/win32/shell/appids)
- [Microsoft: IShellLinkW::SetIconLocation](https://learn.microsoft.com/windows/win32/api/shobjidl_core/nf-shobjidl_core-ishelllinkw-seticonlocation)
- [Apple: Alternate app icons](https://developer.apple.com/documentation/xcode/configuring-your-app-to-use-alternate-app-icons)
