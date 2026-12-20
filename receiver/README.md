# Material Audio Receiver（iPad用、試験版）

PCで再生している**Material Audioの音だけ**を、同じLANにあるiPad 1台へ送ります。PCのほかのアプリやマイクの音は送りません。対象はSpotifyを使わずに起動したMaterial Audioのローカル再生とYouTube Musicの共通音声出力です。Spotifyセッションでは表示されません。
配布方法は、SideStoreで再署名する**実機向けIPA**と、既存のソースZIPの2種類です。受信専用で、Material Audio本体のiPad版やApp Store版ではありません。iPad Air 5・iPadOS 27.2では旧版の接続成功が報告されています。今回のQR読み取り、保存・再接続、出力切り替え、ロック中の再生は実機での確認が必要です。

## SideStoreでインストール（推奨）

Swift Playgroundが `Prewarm failed` で落ちる場合は、この手順ならPlaygroundを使いません。

1. GitHubの [iPad受信アプリのActions](https://github.com/kazaminosuke/material-audio/actions/workflows/ipad-receiver.yml) を開き、対象コミットの**成功した `main` の実行**を選びます。GitHubにログインし、下部の **Artifacts → `MaterialAudioReceiver-ipad-arm64-unsigned`** をダウンロードします。外側のZIPを「ファイル」で展開し、中の **`MaterialAudioReceiver.ipa`** を保存します。IPA自体は展開しません。ZIP内の `LICENSE` と `SOURCE.txt` でライセンスとビルド元を確認できます。任意で、Linuxから同じフォルダーで `sha256sum -c MaterialAudioReceiver.ipa.sha256` を実行できます。成果物が期限切れなら再ビルドが必要です。
2. SideStoreをまだ入れていない場合は、[公式の準備](https://docs.sidestore.io/docs/installation/prerequisites)と[初回導入手順](https://docs.sidestore.io/docs/installation/install)に従います。Linuxでも公式のiloaderから初回セットアップできます。iPadのデベロッパモード、信頼設定、SideStoreが指定するLocalDevVPNを使います。
3. iPadでLocalDevVPNを接続し、**SideStore → My Apps → ＋** から、保存した `MaterialAudioReceiver.ipa` を開きます。ここでSideStoreがあなたのApple Accountを使って署名します。GitHub Actionsでは署名せず、有料のApple Developer Program加入、JIT、Apple ID・証明書・ペアリングファイルのリポジトリ登録は不要です。Apple AccountやSideStoreの端末ペアリングファイルは誰にも送らないでください。
4. ホーム画面から **Material Audio Receiver** を開き、下の「PCとつなぐ」に進みます。初回の「ローカルネットワーク」は許可してください。カメラの許可はQRコードを使うときだけ必要です。SideStore用のVPNはインストール・更新時に使うもので、Material Audio ReceiverがPCと接続するためのVPNではありません。PCに接続できないときは、インストール終了後にLocalDevVPNを切ってから再確認してください。
5. 無料アカウントでは通常7日ごとにSideStoreから更新が必要です。SideStore自身を含むインストール枠は3つです。詳しくは [SideStore FAQ](https://docs.sidestore.io/docs/faq.html)。

### 旧版からの更新とアイコン選択

旧Swiftify Receiverを削除せず、同じ端末・同じ署名チーム・同じアプリIDで上書き更新してください。表示名を変更しましたが、署名前のBundle ID（`org.swiftify.receiver`）とキーチェーンの保存先、接続手順は従来と同じです。再署名時にチームやアプリIDが変わると、以前の接続情報を読み出せません。その場合はPCのQRコードで再度ペアリングしてください。

受信画面の下にある **「アプリアイコン」** を開くと、プレビューを見ながら **「盤ののぞくジャケット（標準）」**（第5稿I04ライト）と **「盤のパルス（ダーク）」**（第4稿08ダーク）を選べます。変更時にはiPadOSの案内が表示されます。選択はPC側や外観モードとは独立しています。ホーム画面の色合いはiPadOSの外観設定によって変わる場合があります。切り替えは対応するiPadOS上のIPA・Xcode版のみで、Playgroundや手動コピー版では表示されません。

### iPad実機でまず確認すること

- 上書き更新後の自動再接続、両アイコンの切り替え、ホーム画面・Spotlightとアプリ再起動後の反映、標準アイコンへの復帰を確認します。

- 許可後、同じLANでPCから鳴ること。PCのみ・iPadのみ・両方、両端の音量、切断と再接続を順に試します。
- **音が鳴っている間**にホーム画面へ戻り、次にiPadをロックして音が続くか確かめます。ロックしたまま自然に次の曲に移るときと、Wi-Fiを切断して戻したときは別々に確認してください。アプリを強制終了した状態や、OSが無音・切断中にアプリを一時停止した後に自動起動することは保証しません。
- ローカルネットワークを拒否した場合は **「設定 → プライバシーとセキュリティ → ローカルネットワーク」** から再度許可します。本アプリは直接IPv4で接続するためBonjourの権限は使いません。Material Audio側の招待コードはSideStoreの端末ペアリングファイルとは別物です。

## Linuxでビルドする場合

LinuxのSwiftでは `Clock.swift` の移植可能な部分を[回帰テスト](../docs/audio-output-devices.md#reproduce-the-checks)できますが、実機用アプリはSwiftUI・AVFoundation・NetworkなどAppleのiPhoneOS SDKに依存します。[Swift公式](https://docs.swift.org/latest/documentation/swiftappleplatforms/)が案内するAppleプラットフォーム向け開発ホストはmacOSです。

[xtool](https://github.com/xtool-org/xtool)はLinuxでの実機向けビルド候補です。ただし、[公式XcodeからのSDKセットアップ](https://xtool.sh/documentation/xtool/installation-linux/)とSwiftPM向けの別構成が必要です。このリポジトリのXcodeプロジェクト、設定・日本語リソースをそのまま使い、SDKや署名情報も配布しないため、今回はmacOSのGitHub Actionsをサポート経路にします。Linuxクロスコンパイルや、その成果物の実機インストールは検証していません。

## iPadだけで前面再生を試す

1. 「ファイル」でZIPをタップして展開します。Swift Playgroundで **SwiftifyReceiver.swiftpm** を開いてください。iPadOS 16以降と、Swift 5.9以降に対応する開発環境を想定しています。表示は英語になる場合があります。
2. 左上のサイドバーから **「App設定」→「機能」** を開き、「ローカルネットワーク」があればそのままにします。なければ「＋」で追加し、理由に「同じWi-Fiに接続したPCのMaterial Audioから暗号化した音声を受信します。」と入力します。Bonjourのサービスは不要です。このソースZIPのPlaygroundでは手入力を使います。マイク、音声認識、Bluetooth、カメラ、写真へのアクセスは不要です。
3. プレビューではなく、コード上部の **「Appを実行」** をタップします。最初は前面で、画面をロックせずに使ってください。接続時の「ローカルネットワーク」の確認で許可します。拒否した場合はiPadの **「設定」→「プライバシーとセキュリティ」→「ローカルネットワーク」** で該当するアプリを確認してください。
4. 下記の「PCとつなぐ」に進みます。ローカルでコードを試すために、App Store ConnectへのアップロードやMaterial Audioのアカウントへのログインはしません。

パッケージを開けない場合は、Swift Playgroundで新しい**App**（ブックではない）を作ります。テンプレートで `@main` があるファイルの内容を、`Manual/SwiftifyReceiver.swift.txt` の全文で置き換えてください。別の方法として、テンプレートの `@main` を含むファイルを削除し、サイドバーの「＋」→「挿入元」から `Manual/SwiftifyReceiver.swift` を1回だけ追加しても構いません。**2通りを併用しない**でください。Xcode側のファイルやテストは追加しません。手順2から進めます。

Playgroundでの実行は、独立したアプリのインストールや配布ではありません。Appleが公開しているPlaygroundの機能一覧には、バックグラウンドモードの「Audio」を追加する手順がありません。ここでは前面での試用を想定し、バックグラウンドや画面ロック中の再生は保証しません。

## PCとつなぐ

1. PCとiPadを信頼できる同一LANに接続し、まずPCとiPadの音量を下げます。iPadはWi-Fi接続が必要です。PCは音声出力デバイスが使える状態にしてください。PC出力が再生時計の基準です。
2. Material Audioの **「設定」→「再生」→「iPadをスピーカーにする（試験機能）」→「アドレスを選択」** から、iPadが届くPCのプライベートIPv4を選択します。VPNや仮想ネットワークのアドレスを選ばないでください。選択するまで音声配信の待受は開きません。
3. PCの **「QRコードを表示」** を押します。QRと手入力用コードは同じ認証情報です。接続成功時または60秒後に隠れますが、隠れるだけでは無効になりません。写真・画面共有・ログに残さないでください。
4. iPadに接続先を残す場合は、先に **「このPCを保存して次回の起動時に自動で接続」** をオンにします。保存しなくても接続できます。
5. iPadの **「QRコードを読み取る」** をタップし、PC画面にカメラを向けます。読み取ると自動で接続が始まります。標準カメラアプリではなく、Material Audio Receiverの中で読み取ってください。
   - **手入力でも接続できます。** カメラを使えない場合は「キャンセル」で戻り、PCに表示された `IPアドレス:ポート/32桁の16進コード` を区切り記号ごと入力して **「接続」** をタップします。旧版PCのコードも利用できます。
6. PCに **「iPadに接続済み」** と表示されたら再生します。最初の出力先は**両方**です。「PCの音量」「iPadの音量」はMaterial Audio全体の音量に対する割合です。「iPadの再生タイミング」は5 ms刻み、±80 msの範囲です。iPad側が遅ければマイナスに調整します。
7. **iPadのみでは、通信が切れてもPCは無音のまま**で曲は進みます。両方モードではPC再生が続きます。通信が途切れると受信側は回数を限って再接続を試みます。終了するときはPCの出力先を**「PC」**に戻してください。iPadの「切断」だけではPCの待ち受けは終了しません。

### ポートを設定する

新規ペアリングの既定値は **TCP 24863** です。停止中に「新規ペアリング用TCPポート」で1024～65535の番号を入力して「ポートを保存」を選ぶと、次回以降もその番号を使います。使用中のときに別のポートへ自動変更することはありません。保存したペアリングを再開すると旧版も含めて元のポートを使うため、変更時は新しいQRで再度ペアリングし、両端で保存し直してください。

### 保存したPCに再接続する

- **iPad側**：保存を選ぶと認証成功後に接続先1台分をこのiPadのキーチェーンだけに保存します。iCloud同期や別端末への移行はしません。次回起動時は自動で、切断後は **「保存済みのPCに再接続」** で接続できます。保存できなかった場合は手入力かQRを使ってください。
- **PC側**：Linuxで対応するシステムキーリングを使える場合は、接続中に **「ペアリングを保存」** を選ぶと、次回も同じ情報を使えます。PC出力に戻した後やPCアプリの再起動後は、iPadを開く前にPCで **「ペアリングを再開」** を押してください。PC側は自動で待ち受けを再開しません。保存せずに待ち受けを終了した場合は、次回は新しいQRか手入力用コードで接続します。
- **接続先の変更**：IPアドレスが変わったり、ポートが使用中だったりして再開できないときは、PCでアドレスを選び直してください。iPadで再接続中なら「切断」してから **「接続に成功したら保存済みのPCを置き換える」** をオンにし、新しいQRを読み取ります。PC側も必要に応じて保存し直します。
- **登録の解除**：PCで **「停止して登録を解除」**、iPadで **「保存済みのPCを削除」**（接続中は **「切断して保存済みのPCを削除」**）を選んでください。片方を削除しても、もう片方にある登録は消えません。PC出力に戻すだけでは保存済みコードは削除されません。「iPadのみ」で登録を解除した後、PCから音を出すには出力先の「PC」を選びます。

接続できないときはPCのアドレス、現在のポート、iPadのローカルネットワーク許可、Wi-Fiの端末間通信制限を確認します。ファイアウォールは自動変更しません。必要な場合のみ所有者が、使用中のLANインターフェースで、iPadのIPからPCの表示中のTCPポートへの通信だけを許可し、終了後はその例外を削除してください。ルーターのポート転送、広い範囲の許可、ファイアウォールの停止は不要です。

## 接続表示とイヤホン・DACの切り替え

- iPadの上部にはPCのアドレス、接続状態、理由がある場合は短い説明が出ます。「接続済み・再生待機中」はPCとの認証が済み、まだ音が流れていない状態。「音声受信中」は音声が届いた段階で、「再生中」は受信側の再生処理も進んでいる状態です。
- AirPods・Bluetooth・有線イヤホン・USB DACはiPadOSで接続します。接続済みの機器はアプリの「音声出力」やコントロールセンターから選びます。アプリはマイクを使わず、iPadOSが選んだメディア出力を尊重します。
- 外部出力が抜けて内蔵スピーカーに切り替わった場合は、意図せず音を出さないためiPad側の音声を保留します。イヤホンを再接続するか、意図してスピーカーを使うときだけ **「iPadのスピーカーで再生」** を押します。ロック中に抜いた場合は、アプリを開いて状態を確認してください。
- 再生中に **「再生タイミングの詳細」** を開くと、通信の往復時間、出力経路の推定遅延、通信の揺らぎに備える時間を確認できます。再生位置を取得できたときは再生待ちの音声と再生時計のずれも表示します。
- iPadOSが報告する出力遅延、再生位置、バッファの長さと通信の揺らぎに応じて自動補正します。出力先の変更時は測り直します。PCと歌詞の基準時刻は同じままです。長時間のずれや通信の乱れを補正するときに短い無音や音飛びが生じる場合があります。
- **補正後の推定遅延** は先読みで吸収できなかった出力遅延の目安です。マイクで実際の音を測った値ではありません。Bluetooth機器内の処理など、iPadOSが把握できない遅延は自動補正できません。必要ならPC側の「iPadの再生タイミング」も併用してください。

## MacでXcodeを使える場合

ZIP内の `Xcode/SwiftifyReceiver.xcodeproj` （リポジトリでは `receiver/SwiftifyReceiver.xcodeproj`）を開き、アプリターゲットのSigning & Capabilitiesで自分のTeam、固有のBundle Identifierを設定します。iPadを接続して実行先に選び、Runします。署名・信頼の確認はデバイスの案内に従ってください。配布や外部へのアップロードは不要です。

このターゲットでは `NSCameraUsageDescription`、`NSLocalNetworkUsageDescription`、`UIBackgroundModes = audio`、AVAudioSessionのplaybackカテゴリを設定しています。Background Modesの「Audio, AirPlay, and Picture in Picture」が有効なことを確かめ、まず前面での再生、次にホームへの移動と画面ロック、Wi-Fi復帰、ヘッドホン取り外しを個別に確認します。iPadOSの中断・停止や再接続時に無音になる可能性があります。Linuxでの処理試験だけではこれらの挙動は判定できません。

## 参考

- Apple: [アプリアイコンの構成](https://developer.apple.com/documentation/xcode/configuring-your-app-icon)、[代替アイコンの設定](https://developer.apple.com/documentation/xcode/configuring-your-app-to-use-alternate-app-icons)、[キーチェーンのアクセスグループ](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)
- Apple: [ファイルの追加](https://support.apple.com/ja-jp/guide/playgrounds-ipad/itc18b7bce9d/ipados)、[Appの実行](https://support.apple.com/ja-jp/guide/playgrounds-ipad/itc650868b1f/ipados)、[App設定と配布](https://support.apple.com/ja-jp/guide/playgrounds-ipad/itc65b2d9a15/ipados)
- Apple: [Playgroundの機能一覧](https://developer.apple.com/documentation/swift-playgrounds/project-capabilities)、[ローカルネットワーク](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)、[再生用オーディオセッション](https://developer.apple.com/documentation/avfaudio/avaudiosession/category-swift.struct/playback)
- 受信側ソースコードのライセンスはGPL-3.0-or-laterです。ZIP内のLICENSEを参照してください。
