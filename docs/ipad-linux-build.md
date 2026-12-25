# iPad アプリを Linux で確認する

iPad アプリの正式なビルドは GitHub Actions（`.github/workflows/ipad-app.yml`、macOS 26、Xcode 26.6）で行う。ここでは、push の前に CachyOS の PC で確認する方法を書く。sudo も Apple ID も使わない。

| やりたいこと | コマンド | 必要なもの |
| --- | --- | --- |
| すぐ終わる確認 | `tools/ipad-linux-check.sh --fast` | swift、python、bwrap、7z |
| ふだんの確認 | `tools/ipad-linux-check.sh` | 上に加えて rustup、clang |
| コアのテストも実行 | `tools/ipad-linux-check.sh --full` | 同上 |
| `ipad/App` のコンパイル | `tools/ipad-linux-build.sh` | Xcode（下記） |

## Xcode なしで分かること

| 名前 | 内容 |
| --- | --- |
| `syntax` | アプリ、コア、テスト、レシーバーの Swift の構文 |
| `project` | `MaterialAudio.xcodeproj` が最新か |
| `strings` | 日本語訳の漏れ |
| `ipa` | IPA の検査プログラムのテスト |
| `plist` | `Info.plist` の形式 |
| `assets` | アイコンと画像を `Assets.car` にできるか |
| `core` | `MaterialAudioCore` と `CMaterialColor` のビルド（Linux 用） |
| `rust` | `spotify-core` の iPad 向けの型検査 |
| `loopback` | `tools/ipad-loopback.sh`（`--full` のときだけ） |

**`ipad/App` の型検査は含まれない。** SwiftUI と UIKit の定義は Apple の SDK にしかないため、存在しない名前、`override` の付け忘れ、`MainActor` の誤りは見つからない。CI でこれまでに出た Swift のコンパイルエラーはこの種類で、構文の誤りではなかった。

`rust` は C のコードを空のオブジェクトに置き換え、QuickJS の定義を PC のヘッダーから作る。Rust の誤りは見つかるが、C の誤りとリンクの失敗は見つからない。

## Xcode を用意する

SDK は Xcode に含まれ、入手には Apple ID でのサインインと使用許諾への同意が必要になる。非公式の配布元や CI のランナーからコピーしない。使用許諾の内容は自分で確認する。

1. ブラウザーで <https://developer.apple.com/download/all/?q=Xcode%2026.6> を開き、`Xcode_26.6_Apple_silicon.xip` をダウンロードする。CI と同じバージョン（17F113）で、容量は 2〜3 GB ほど（近いバージョンからの推定）。`Xcode_26.6_Universal.xip` でもよい。
2. 次を実行する。

   ```sh
   tools/ipad-linux-build.sh --xcode ~/Downloads/Xcode_26.6_Apple_silicon.xip
   ```

チェックサムを確かめ、必要な部分だけを取り出し、続けてアプリをコンパイルする。2 回目からは `tools/ipad-linux-build.sh` だけでよい。

26.6 で SDK と Swift の組み合わせによるエラーが出たときは、`Xcode_27.1.xip` を試す。xtool の手順書が指定しているバージョンで、PC の Swift と同じ 6.4 系になる。ただし CI とは SDK が変わる。

## 制限

- **SDK を使うコンパイルは、まだ一度も成功を確認していない。** 確認したのは、中身のない Xcode を使って SDK が必要になる手前まで進むことだけ。
- `AppTests` と `AppUITests` はコンパイルしない。シミュレーターも使えない。
- `--ipa` の IPA は動作確認用。xtool 2.0.0-beta.5 は代替アイコン（`PulseDark`）を無視し、仮の署名も付けるため、`receiver/package_ipa.py` の検査に通らない。iPad に入れる IPA は CI のものを使う。
- 今後 `.metal` ファイルを追加すると、Apple の Windows 用 Metal ツールと Wine が必要になる。今のシェーダーは実行時にコンパイルするので影響しない。

## 置き場所

すべて `~/.local/opt/ipad-build` に入る（`IPAD_BUILD_PREFIX` で変更できる）。やめるときはこのフォルダーを消せばよい。例外は、rustup に追加する `aarch64-apple-ios`、cargo と SwiftPM のキャッシュ、`--full` が使う `spotify-core/target`。

xtool は `tools/ipad-linux-xtool.sh` が固定バージョンをダウンロードし、SHA-256 を確かめる。実行時はネットワークとホームフォルダーから切り離す。

[stx](https://github.com/l-ituki8000/stx) は使わない。Xcode プロジェクトのビルドは xtool を呼び出すだけで、公開リポジトリには本体のソースもバイナリもない。`setup.sh` は既定の構成でも sudo でパッケージを入れる。
