# RX5 iOS App

用 iPhone 連上 SNJ RX5 行車記錄器的 WiFi:看即時畫面、瀏覽與下載影片、播放、存進「照片」。App 能送的指令全部列在 RX5Kit 的封閉清單裡:讀取類之外,只開放切換即時畫面配置(3028)、開始 / 停止錄影(2001)、回到錄影模式(3001)和 7 項錄影設定;不會刪記錄器上的檔案、不改時間與韌體。

協定與實機結果見 `PROTOCOL.md` 第 0 / 0.1 節。

## 功能

| 分頁 | 做什麼 |
|---|---|
| 連線 | 一鍵連線(自動加入名稱以 `SNJRX` 開頭的記錄器 WiFi;記錄器 WiFi 沒有密碼),或在「設定」連好後按「已經在設定連好了」。連上後先驗證記錄器的識別碼,不符就停在錯誤畫面,不送其他指令 |
| 即時畫面 | 顯示記錄器的 MJPEG 畫面(16:9)。切到別的分頁、App 進背景、或下載進行中會暫停,把頻寬留給下載 |
| 影片 | 影片清單(前鏡頭 A、後鏡頭 B 配成一組),縮圖、新到舊 / 舊到新、鏡頭 / 日期 / 只看鎖定篩選、下拉重新整理。點進去選前或後,下載 |
| 已下載 | 手機上的 MP4:播放、存到照片、刪除本機檔(只刪 App 裡的複本) |

連線後上方會出現狀態條:已斷線重新連線中、記錄器在回放模式(忙碌)、下載進度。

## 需求

- Xcode 27、iOS 16 以上、只支援 iPhone
- 簽章 team:自己的 Apple Developer team;Bundle ID 改成自己的
- 一鍵連線需要 Hotspot Configuration entitlement(已在 `RX5App/Config/RX5App.entitlements`),模擬器不支援加入 WiFi,只能用實機
- 沒有第三方依賴;`RX5Kit` 是本地 Swift package(`ios/RX5Kit`),App 專案以相對路徑引用

## 建置與執行

模擬器(只確認能編譯,連不到記錄器):

```
xcodebuild -project ios/RX5App/RX5App.xcodeproj -scheme RX5App \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
```

實機:

1. 用 Xcode 開 `ios/RX5App/RX5App.xcodeproj`,Signing 選自己的 team(Automatic)。
2. 接上 iPhone,選它當目的地,按 Run。第一次要在 iPhone 的「設定 > 一般 > VPN 與裝置管理」信任開發者。
3. 機車旁:記錄器電源開著,開啟 App,按「一鍵連線」(免費個人 team 簽的版本沒有這個權限,改到「設定 > Wi-Fi」連好後按「已經在設定連好了」)。

### 臨時用免費個人 team 裝到手機

免費個人 team 不支援 Hotspot,所以要換空的 entitlements 和另一個 bundle ID(bundle ID 全 Apple 唯一,不能讓免費 team 先佔掉 `com.example.OpenRX5`)。專案設定不用改,只在指令覆寫:

```bash
printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict/></plist>\n' > /tmp/empty.entitlements
xcodebuild -project RX5App/RX5App.xcodeproj -scheme RX5App -configuration Debug \
  -destination 'id=<iPhone UDID>' -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=<你的 team ID> PRODUCT_BUNDLE_IDENTIFIER=<你的 bundle id> \
  CODE_SIGN_ENTITLEMENTS=/tmp/empty.entitlements build
xcrun devicectl device install app --device <iPhone UDID> <DerivedData>/Build/Products/Debug-iphoneos/RX5App.app
```

這版沒有一鍵連線,7 天後要重裝;手機第一次要到「設定 > 一般 > VPN 與裝置管理」信任開發者。

## 執行 RX5Kit 測試

```
cd ios/RX5Kit && swift test
```

整檔 remux 測試需要 `samples/` 裡的 62.3 秒真實 TS(不進 git);沒有 samples 時這些測試會跳過。

## 權限與原因

| 權限 | 為什麼 |
|---|---|
| 區域網路(`NSLocalNetworkUsageDescription`) | 記錄器在 `192.168.1.254`,連它需要區域網路權限 |
| 加入 WiFi(Hotspot Configuration) | 一鍵連線;用 `NEHotspotConfiguration(ssidPrefix: "SNJRX")` 加入開放網路,App 不處理任何密碼 |
| 照片:只新增(`NSPhotoLibraryAddUsageDescription`) | 「存到照片」。只要新增權限,App 讀不到你的相簿 |
| ATS:只開 `NSAllowsLocalNetworking` | 記錄器只有 HTTP。沒有開 `NSAllowsArbitraryLoads` |

App 只記住上一次用的 WiFi 名稱(`UserDefaults`,不是祕密),下次自動帶入。

## 指令範圍與保護

- 指令只能從 RX5Kit 的封閉清單 `ReadCommand` 送出:3016、8005、3012、3037、3014、3015、3017、2016、2009、3024、3019,全部不帶參數;App 用到 3016、8005(連線)、3037(忙碌狀態)、3015(清單),以及設定頁的 3014、3012、3017、2016、2009。
- 寫入只能從 `WriteCommand` 送出:3028、2001、3001(par=1),以及 7 項設定(2003 不允許 0、2011、2007、2008、2012、2006、3007),每個值都先比對允許清單。設定要在停錄時寫入,流程是停錄 → 寫入 → 讀回 → 依原狀態恢復錄影。
- 不送 2019、3029(回應含 WiFi 密碼)、3005/3006、時間、解析度、刪檔、格式化、韌體等其他指令。
- 檔案網址只能由 3015 回報的路徑組出(`A:\Novatek\` 底下、副檔名 `.TS`、沒有 query)。不抓目錄 HTML(裡面有 `?del=1` 刪除連結)。
- 下載到手機的 `.TS` 轉成 MP4 後就刪掉;「刪除本機檔」只動 App 自己的檔案。
- 下載完整性:收到的大小必須等於清單的 `SIZE` 與 HEAD 的 `Content-Length`,否則判定失敗,不產生 MP4。

## 已知限制

- 下載約 1.2 MB/s,一段 3 分鐘(約 279 MB / 鏡頭)約 4 分鐘,所以**不能邊下邊播**,只能下載完再播。
- 這台沒有 RTSP,即時畫面只有 640×360 的 MJPEG。
- 記錄器的檔案伺服器一次只能一條下載:App 同時只下載一個檔案,下載中其他下載按鈕停用;縮圖和即時畫面也會暫停。
- 下載中請把 App 留在前景(下載時螢幕不會自動鎖定)。App 進背景會被系統暫停,連線中斷後已下載的部分會保留,按「繼續下載」從中斷處接續。
- 流水號最大的那一組視為「錄影中」,不能下載(它的檔案長度還在變動)。即使記錄器沒在錄,這一組也會被當成錄影中,這是刻意保守。
- 「鎖定」以檔案屬性 33 判斷,是推論,實機還沒看過鎖定的檔案。
- 檔名時間是記錄器的時鐘;時鐘曾經被重設的檔案會顯示成 2021 年,清單依記錄器的流水號排序,不依顯示的日期。
- 這一版沒有:設定頁、校時、刪除記錄器上的檔案、前後並排同步播放、播放記錄器上的影片(3001)。這些都需要寫入指令,之後逐項確認才加。
- 下載的 MP4 在 `Application Support/Videos`,不進 iCloud 備份;縮圖在 `Caches/thumbs`,系統可能清掉,會自動重抓。

## 疑難排解

**連不到記錄器 / 一直逾時**
先確認 iPhone 的 WiFi 真的連在記錄器上(名稱以 `SNJRX` 開頭)。記錄器的 WiFi 沒有網際網路,iOS 可能提示「無網際網路連線」,請保持連著,不要切到行動網路。

**區域網路權限**
第一次連線時系統會問是否允許本 App 使用區域網路,選「允許」。若先前按了「不允許」,連線會失敗,App 會提示「可能沒有允許區域網路」:到「設定 > RX5」打開「區域網路」,再回來重試。

**ATS 對 IP 位址的處理(未驗證)**
App 只開 `NSAllowsLocalNetworking`。iOS 是否對 `192.168.1.254` 這種 IP 位址直接放行,還沒在實機驗證。如果實機出現 ATS 錯誤(App Transport Security policy 擋下),**不要**自行加 `NSAllowsArbitraryLoads`,先開 issue 回報。

**一鍵連線失敗**
- 系統詢問是否加入網路時要選「加入」;選「取消」會顯示「你取消了加入網路」。
- 模擬器不支援加入 WiFi。
- 想讓 iOS 忘記這個網路:「設定 > Wi-Fi」點記錄器網路旁的 ⓘ,選「忽略此網路」。
- 一鍵連線不行時,改到「設定 > Wi-Fi」手動連,回 App 按「已經在設定連好了」。

**畫面或下載突然停了**
上方會出現「已斷線,重新連線中」,App 會自動重試;連上後即時畫面自動恢復,下載按「繼續下載」續傳。
