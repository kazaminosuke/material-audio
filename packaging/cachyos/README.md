# Material Audio（CachyOS 向けユーザーインストール）

Spotify を無効にした Release ビルドです。CachyOS の Qt 6 をそのまま使い、root 権限なしで現在のユーザーにインストールします。

## インストール・更新

```sh
./install.sh
```

同じ操作で更新もできます。アプリ本体は `~/.local/opt/swiftify` に丸ごと置き換え、`swiftify` コマンド（`~/.local/bin/swiftify`）、アプリケーションランチャーの項目、アイコンを `~/.local` に登録します。設定（`~/.config/Swiftify`）、データ（`~/.local/share/Swiftify`）、キャッシュ（`~/.cache/Swiftify`）、キーリングに保存した YouTube Music の接続はインストーラーが変更しません。アプリの初回起動時に行う歌詞・スマートプレイリストの移行と復元条件は、[ブランド移行の説明](../../docs/branding-migration-ja.md)を参照してください。起動中に更新した場合は、終了して起動し直すと新しい版になります。

## 起動

アプリケーションランチャーで「Material Audio」を選ぶか、ターミナルで `swiftify` を実行します。通信なしでローカル音楽だけを開く場合は `swiftify --local-only` です。

曲のメニューの「歌詞ツール」で、歌詞の翻訳、読みがな、AI によるタイミング補正ができます。モデルの重みは同梱しません。「設定」→「AI」で取得します。TIFA は利用条件を確認してから個別に取得・選択してください。

`BUILD-INFO` の `ai=vulkan` は Vulkan 対応ビルドという意味で、GPU の使用実績ではありません。対応する GPU ドライバーがなければ自動選択では CPU を使います。TIFA の境界補正は CPU 専用です。

## アンインストール

```sh
./uninstall.sh
```

アプリ本体、コマンド、ランチャー項目、アイコンを削除します。設定・データ・キャッシュ・接続は残るので、再インストールするとそのまま使えます。YouTube Music の接続を消す場合は、アンインストール前に「設定」→「アカウント」→「接続を解除」を使います。

## 必要なパッケージ

`qt6-base`、`qt6-declarative`、`qt6-wayland`、`qcoro`、`libsecret`、`libpulse`、`alsa-lib`、`openssl`、`vulkan-icd-loader`。AI ヘルパーには CPU のみで使う場合も Vulkan ローダーが必要です。アカウント接続には Firefox を使います。

ソースからの Release ビルドには通常のビルドツールに加えて `vulkan-headers`、`spirv-headers`、`shaderc`、`libarchive`、`ffmpeg`、`pkgconf`、`curl`、`patchelf`、`python` が必要です。`tools/build-cachyos-release.sh --jobs 1 --install` は公式の ONNX Runtime CPU 版を取得し、SHA-256 を検証して TIFA 用に同梱します。Qt はシステム版を使うため、Qt のマイナーバージョン以上が更新されたら再ビルドしてください。Vulkan 対応や TIFA の動作確認に失敗した場合はインストール前に停止します。

「設定 → 外観 → アプリアイコン」で既定・代替を切り替えられます。ランチャーは同じ起動項目のままです。詳しくは [改名とアイコンの切り替え](../../docs/branding-migration-ja.md) を参照してください。
