# Material Audio のスタートメニュー用アイコン

Windows 版はインストーラーを使わない ZIP 配布です。フォルダー一式を常用する場所に展開し、その中の `bin` フォルダーで PowerShell を開きます。次のうち一方を実行すると、自分のスタートメニューに「Material Audio」が追加されます。後から同じコマンドで切り替えられます。

```powershell
# 既定：盤ののぞくジャケット（I04 ライト）
.\material-audio-shortcut.exe --default

# 代替：08 ダーク
.\material-audio-shortcut.exe --alternate
```

- 管理者権限は不要です。アプリ起動時や、引数を付けずにこのツールを起動した場合には作成しません。
- 変更するのはこのフォルダーの `swiftify.exe` を開く、同一アプリ ID の `Material Audio.lnk` だけです。別のアプリや別の配置先との名前の衝突はエラーになります。移動した場合は、元のショートカットのリンク先を確認し、不要なら削除してから再作成してください。
- ウィンドウと通知領域のアイコンはアプリ内の設定で切り替えます。Explorer で見る実行ファイルのアイコンは I04 のままです。既存のピン留めは変更しません。表示が古い場合は、スタートメニューからピン留めし直してください。
- 旧版と同じ実行ファイル名および [AppUserModelID](https://learn.microsoft.com/windows/win32/shell/appids) を保ち、[Windows 標準のショートカット](https://learn.microsoft.com/windows/win32/api/shobjidl_core/nf-shobjidl_core-ishelllinkw-seticonlocation) のアイコン参照だけを切り替えます。アプリの設定、ライブラリ、ログイン情報は移行・削除しません。
