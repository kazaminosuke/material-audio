# Swiftify Receiver（iPad用、試験版）

PCで再生している**Swiftifyの音だけ**を、同じLANにあるiPad 1台へ送ります。PCのほかのアプリやマイクの音は送りません。対象はSpotifyを使わずに起動したSwiftifyのローカル再生とYouTube Musicの共通音声出力です。Spotifyセッションでは表示されません。
この配布物は**ソースコード**です。インストール済みのアプリ、署名済みIPA、App Store版ではありません。
iPad Air 5を含む実機、Playgroundでのビルド、AppleのSDKでの型検査・署名は未確認です。

## iPadだけで前面再生を試す

1. 「ファイル」でZIPをタップして展開します。Swift Playgroundで **SwiftifyReceiver.swiftpm** を開いてください。iPadOS 16以降と、Swift 5.9以降に対応する開発環境を想定しています。表示は英語になる場合があります。
2. 左上のサイドバーから **「App設定」→「機能」** を開き、「ローカルネットワーク」があればそのままにします。なければ「＋」で追加し、理由に「同じWi-Fi上のSwiftify PCから暗号化した音声を受信します。」と入力します。Bonjourのサービスは不要です。マイク、音声認識、Bluetooth、カメラ、写真へのアクセスも不要です。
3. プレビューではなく、コード上部の **「Appを実行」** をタップします。最初は前面で、画面をロックせずに使ってください。接続時の「ローカルネットワーク」の確認で許可します。拒否した場合はiPadの **「設定」→「プライバシーとセキュリティ」→「ローカルネットワーク」** で該当するアプリを確認してください。
4. 下記の「PCとつなぐ」に進みます。ローカルでコードを試すために、App Store ConnectへのアップロードやSwiftifyアカウントへのログインはしません。

パッケージを開けない場合は、Swift Playgroundで新しい**App**（ブックではない）を作ります。テンプレートで `@main` があるファイルの内容を、`Manual/SwiftifyReceiver.swift.txt` の全文で置き換えてください。別の方法として、テンプレートの `@main` を含むファイルを削除し、サイドバーの「＋」→「挿入元」から `Manual/SwiftifyReceiver.swift` を1回だけ追加しても構いません。**2通りを併用しない**でください。Xcode側のファイルやテストは追加しません。手順2から進めます。

Playgroundでの実行は、独立したアプリのインストールや配布ではありません。Appleが公開しているPlaygroundの機能一覧には、バックグラウンドモードの「Audio」を追加する手順がありません。ここでは前面での試用を想定し、バックグラウンドや画面ロック中の再生は保証しません。

## PCとつなぐ

1. PCとiPadを信頼できる同一LANに接続し、まずPCとiPadの音量を下げます。iPadはWi-Fi接続が必要です。PCは音声出力デバイスが使える状態にしてください。PC出力が再生時計の基準です。
2. Swiftifyの **「設定」→「再生」→「iPadをスピーカーにする（試験機能）」→「アドレスを選択」** から、iPadが届くPCのプライベートIPv4を選択します。VPNや仮想ネットワークのアドレスを選ばないでください。選択するまで音声配信の待受は開きません。
3. **「コードを表示」** を押します。iPadの入力欄に `IPアドレス:ポート/32桁の16進コード` を区切り記号ごと入力し、**Connect（接続）** をタップします。コードは60秒で隠れますが、隠れるだけでは無効になりません。ほかの人に渡したり、写真やログに残したりしないでください。
4. 「iPadと接続中」になったら再生します。最初の出力先は**両方**です。「PCの音量」「iPadの音量」はSwiftify全体の音量に対する割合です。「iPadの再生タイミング」は5 ms刻み、±80 msの範囲です。iPad側が遅ければマイナスに調整します。
5. **iPadのみでは、通信が切れてもPCは無音のまま**で曲は進みます。勝手にPCから音が出ないためです。受信側は同じコードで再接続を試みます。続けて失敗した場合やヘッドホンを外した場合は再度接続してください。両方モードではPC再生が続きます。
6. 終了するときはPCの出力先を**「PC」**に戻します。待受とペアリングを終了し、元のPC出力に戻します。iPad側のDisconnect（切断）だけではPCのコードを失効させません。

接続できないときはPCのアドレス、現在のポート、iPadのローカルネットワーク許可、Wi-Fiの端末間通信制限を確認します。ファイアウォールは自動変更しません。必要な場合のみ所有者が、使用中のLANインターフェースで、iPadのIPからPCの表示中のTCPポートへの通信だけを許可し、終了後はその例外を削除してください。ポートはセッションごとに変わります。ルーターのポート転送、広い範囲の許可、ファイアウォールの停止は不要です。

## MacでXcodeを使える場合

ZIP内の `Xcode/SwiftifyReceiver.xcodeproj` （リポジトリでは `receiver/SwiftifyReceiver.xcodeproj`）を開き、アプリターゲットのSigning & Capabilitiesで自分のTeam、固有のBundle Identifierを設定します。iPadを接続して実行先に選び、Runします。署名・信頼の確認はデバイスの案内に従ってください。配布や外部へのアップロードは不要です。

このターゲットでは `NSLocalNetworkUsageDescription`、`UIBackgroundModes = audio`、AVAudioSessionのplaybackカテゴリを設定しています。Background Modesの「Audio, AirPlay, and Picture in Picture」が有効なことを確かめ、まず前面での再生、次にホームへの移動と画面ロック、Wi-Fi復帰、ヘッドホン取り外しを個別に確認します。iPadOSの中断・停止や再接続時に無音になる可能性があります。Linuxでの処理試験だけではこれらの挙動は判定できません。

## 参考

- Apple: [ファイルの追加](https://support.apple.com/ja-jp/guide/playgrounds-ipad/itc18b7bce9d/ipados)、[Appの実行](https://support.apple.com/ja-jp/guide/playgrounds-ipad/itc650868b1f/ipados)、[App設定と配布](https://support.apple.com/ja-jp/guide/playgrounds-ipad/itc65b2d9a15/ipados)
- Apple: [Playgroundの機能一覧](https://developer.apple.com/documentation/swift-playgrounds/project-capabilities)、[ローカルネットワーク](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)、[再生用オーディオセッション](https://developer.apple.com/documentation/avfaudio/avaudiosession/category-swift.struct/playback)
- 受信側ソースコードのライセンスはGPL-3.0-or-laterです。ZIP内のLICENSEを参照してください。
