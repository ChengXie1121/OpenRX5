<p align="center">
  <img src="ios/RX5App/RX5App/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="128" alt="OpenRX5 App 圖示">
</p>

<h1 align="center">OpenRX5</h1>

<p align="center">
  <b>SNJ RX5</b> 機車行車記錄器的開源 iOS App,附逆向整理的 WiFi 協定文件。
</p>

<p align="center"><a href="README.md">English</a> | <b>繁體中文</b></p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-iOS%2016%2B-black">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5.9-orange">
  <img alt="Dependencies" src="https://img.shields.io/badge/dependencies-none-brightgreen">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-blue">
</p>

> [!IMPORTANT]
> OpenRX5 是非官方專案,與行車記錄器廠商無關,也未經廠商認可。協定是為了互通而整理的。
> 這個 repo **不含**廠商的 APK、原生函式庫或反編譯原始碼。

---

## 為什麼做這個

RX5 原廠 App 以 Android 為主。OpenRX5 是一個小而可審核的 iPhone App,只做在路邊真正用得到的事:連線、
看鏡頭畫面、找到片段、下載、存進「照片」。App 能送給記錄器的每一個指令都列在一個封閉的 Swift enum 裡,
你可以清楚核對它會對你的裝置做什麼。

## 功能

| 分頁 | 做什麼 |
|---|---|
| **連線** | 用 `NEHotspotConfiguration` 一鍵加入記錄器的開放 WiFi(SSID 前綴 `SNJRX`),或使用已經連好的網路。送出心跳後先核對記錄器身分(指令 8005),核對通過才送其他指令。 |
| **即時畫面** | 透過 `NWConnection` 直接連 port 8192 看 MJPEG 即時畫面。可切換只看前、只看後、兩種子母畫面,以及 App 自己切出的「上前下後」。下載進行中會自動暫停。 |
| **影片** | 片段清單,前鏡頭(A)與後鏡頭(B)配成一組;縮圖從檔案前 256 KB 解出;可依鏡頭、日期、鎖定(G-sensor)片段排序與篩選。 |
| **已下載** | 可續傳的下載並檢查大小、在手機上把 TS 重新封裝成 MP4(不重新編碼)、播放、存進「照片」(只要「新增」權限)。 |
| **設定** | 讀取記錄器狀態,可修改 7 項錄影設定(見「安全設計」)。 |

## 安全設計

App 把記錄器當成不能弄壞的東西來對待。

- **封閉的指令集合。** 讀取只能經過 `ReadCommand`,寫入只能經過 `WriteCommand`(都在 `RX5Kit`)。不在這兩個
  enum 裡的指令送不出去。時間、解析度、WDR、刪檔、格式化、韌體相關指令刻意不收。
- **寫入有限制、會核對。** 允許的寫入:即時畫面配置(3028)、開始 / 停止錄影(2001)、回到錄影模式(3001),
  以及 7 項設定:循環錄影長度(2003,不允許關閉)、G-sensor(2011)、錄音(2007)、日期浮水印(2008)、
  開機錄影(2012)、移動偵測(2006)、自動關機(3007)。每個值都先比對允許清單。記錄器在錄影中會默默忽略
  設定指令,所以設定照「停錄 → 寫入 → 讀回 → 恢復錄影」的順序寫入。
- **不讀敏感資料。** 指令 3029 會回傳 WiFi 密碼,App 從不送這個指令。
- **限制檔案存取。** 下載網址只能由片段清單回報的路徑組成(`A:\Novatek\…\*.TS`,不帶 query)。不抓目錄的
  HTML 頁面(裡面有刪除連結),也拒絕 HTTP 轉址。
- **下載完整性。** 收到的大小必須同時等於清單的檔案大小與 HEAD 的 `Content-Length`。重新封裝時先寫暫存檔,成功才
  搬到正式位置;已經存在的 MP4 不會被覆蓋。

## Repo 結構

```
.
├── PROTOCOL.md          WiFi 協定:指令、回應格式、實機驗證結果(第 0 節)
├── ios/
│   ├── RX5Kit/          Swift package:協定、檔案傳輸佇列、MJPEG、MPEG-TS 解析、MP4 重新封裝
│   └── RX5App/          SwiftUI App
├── tools/               在實機上驗證協定用的 Python 探測腳本(在手機的 shell 裡跑)
└── fixtures/            實機抓下來的記錄器回應(密碼已遮罩,不含鏡頭畫面)
```

## 協定速覽

RX5 的行為跟 Novatek 方案的記錄器一樣:

| 項目 | 值 |
|---|---|
| 記錄器 IP | `192.168.1.254`(開放 WiFi,SSID 以 `SNJRX` 開頭) |
| 指令 API | `GET /?custom=1&cmd=<id>[&par=<n>]`,回應是 XML |
| 即時畫面 | port `8192` 的 MJPEG |
| 片段清單 | 指令 3015,檔案在 `A:\Novatek\` 底下,前鏡頭 `A` / 後鏡頭 `B` |
| 影片格式 | MPEG-TS,H.264 1920×1080,AAC 32 kHz 單聲道 |

完整內容見 [`PROTOCOL.md`](PROTOCOL.md),包括哪些經實機驗證、哪些只來自靜態分析。

## 建置

需求:Xcode 27、iOS 16 以上,只支援 iPhone。沒有第三方依賴。

```bash
# 函式庫測試(macOS)
cd ios/RX5Kit && swift test

# App 模擬器建置(只確認能編譯;模擬器無法加入記錄器的 WiFi)
xcodebuild -project ios/RX5App/RX5App.xcodeproj -scheme RX5App \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build
```

要裝到手機:用 Xcode 開 `ios/RX5App/RX5App.xcodeproj`,選自己的簽章 team、改成自己的 Bundle ID,再執行。
一鍵連線需要 Hotspot Configuration entitlement(付費開發者帳號)。用免費個人 team 的話,照
[`ios/README.md`](ios/README.md) 的覆寫指令建置,改從 iOS「設定」連 WiFi。

### 需要實拍影片的測試

下列檔案不存在時,解碼實拍影片的媒體測試會**自動跳過**:

- `ios/RX5Kit/Tests/RX5KitTests/Fixtures/020A_head_2MB.ts`:前鏡頭片段的前 2 MB
  (`head -c 2097152 <片段>.TS`)
- `samples/2026_1116_080736_020A.TS` 與 `samples/2026_1116_080736_019B.TS`:完整的前、後鏡頭片段

放入你自己的 RX5 錄影就能跑完整測試。沒有這些檔案時:135 個測試、14 個跳過、0 個失敗。

## 現況

個人專案,以實際的 RX5 開發。App 能送的每一個寫入指令,以及 7 項設定「停錄 → 寫入 → 讀回 → 恢復錄影」的
流程,都先用 `tools/` 的探測腳本在實機上驗證過(見 `PROTOCOL.md` 第 0 節)。不支援:校時、刪除記錄器上的
片段、韌體。

歡迎開 issue 或 PR,特別是其他 RX5 韌體版本,或其他 Novatek 方案記錄器的測試結果。

## 授權

[MIT](LICENSE)
