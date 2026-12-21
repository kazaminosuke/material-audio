# iPad 版 Material Audio

`ipad/` の SwiftUI アプリ（iPadOS 17 以降）。曲は iPad で再生し、PC に任せるのは次の 2 つだけ。

- **PC スピーカー**: 既存の [Material Audio Receiver](../receiver/README.md) と同じコードを、アプリの 1 つの画面として使う。
- **歌詞タイミングの補正**: PC の AI モデルで推定し、結果だけを受け取る。

YouTube Music にはまだ接続していない。`CatalogService` の実装（`DemoCatalog`）が自作の曲と歌詞を持ち、音はアプリが生成する。「ファイル」アプリから取り込んだ音楽も再生できる。曲の取得元と再生は `CatalogService`・`PlaybackEngine` の境界で分けてあり、差し替えても画面と状態管理は変わらない。

## 画面

- ホーム、検索、ライブラリ（プレイリスト、このiPad内の曲、最近の再生、高評価）、アルバム・アーティストの一覧
- ミニプレーヤーと全画面プレーヤー。横長では曲と歌詞・キューを2列に並べる
- キュー（次に再生、追加、削除、並べ替え、似た曲の自動追加）、シャッフル、リピート
- 同期歌詞（行・単語の強調、追従、タップで移動、曲ごとの遅延、表示方法、編集と取り込み）
- 設定（外観、視差効果、アプリアイコン、自動再生、PC での補正、接続エラーの再現）

## SideStore で入れる

GitHub Actions の [`ipad-app.yml`](../.github/workflows/ipad-app.yml) の成果物 `MaterialAudio-ipad-arm64-unsigned` を取得し、中の `MaterialAudio.ipa` を SideStore に渡す。受信専用アプリ（`org.swiftify.receiver`）とは別のアプリ（`org.swiftify.materialaudio`）として入る。無料の Apple ID では同時に入れられるアプリの数に限りがある。受信アプリに保存したペアリングは引き継がれないため、このアプリでもう一度ペアリングする。

## PC で歌詞タイミングを補正する

1. PC の「設定 → 再生 → iPadをスピーカーにする」でペアリングし、PC 側で「ペアリングを保存」する。iPad 側は接続前に「このPCを保存して次回の起動時に自動で接続」をオンにする。
2. 同じ画面の「iPad用の歌詞タイミング」で **開始** を押す。PC アプリの起動時には自動で開始しない。
3. PC の「設定 → AI」で同期モデルを入れておく。
4. iPad で歌詞の操作から「PCでタイミングを補正」を選ぶ。設定で自動にもできる。

待ち受けは保存したスピーカーのポートの次の番号（既定 **24864**）。ファイアウォールは自動では変更しないので、必要なら iPad の IP からこのポートへの通信を許可する。

PC は受け取った音声と歌詞を、手元の曲と同じ判定（[AI 機能](ai-features.md)のタイミング補正）にかける。信頼できない結果は返さず、PC には何も保存しない。結果は iPad に曲ごとに保存し、元の歌詞は変えない。歌詞を編集すると古い結果は使わない。単語単位の時刻がある歌詞は送らない。内蔵のデモ曲には歌声がないため、補正は「信頼できるタイミングが得られませんでした」になる。

### 通信（SA01）

スピーカーと同じ招待の 128 bit の鍵を使う。PC が `SA01` と 16 バイトの乱数を送り、iPad は 16 バイトの乱数と `HMAC-SHA256(鍵, "ai-client" ‖ hello ‖ nonce)` を返す。PC も `"ai-server"` で自分を証明する。以後は方向ごとの鍵 `HMAC(鍵, "ai-c2s" / "ai-s2c" ‖ hello ‖ nonce)` で AES-256-GCM のレコードを送る（4 バイトの長さ、nonce は連番）。本文の先頭は `J`（JSON）か `P`（16 kHz モノラル 16 bit の音声）。レコードは 96 KiB、要求の JSON は 256 KiB、音声は 15 分まで。同時に受けるのは 1 件で、切断や中止で PC の推論も止まる。前方秘匿性はない。

## 開発

```sh
swift test --package-path ipad     # 画面に依存しない部分（Linux でも動く）
tools/ipad-loopback.sh             # PC の実装と 127.0.0.1 で通信する試験
python3 -I ipad/check_strings.py   # 日本語の漏れ
python3 ipad/generate_xcodeproj.py # ファイルを足したり消したりしたら実行する
```

画面（SwiftUI）のコンパイルは macOS が必要で、CI が行う。
