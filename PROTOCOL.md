# SNJ RX5 WiFi 協定逆向筆記(靜態分析 + 實機驗證)

> **未實機驗證**:這份文件裡的每一條指令、每一個 IP、port、回應格式和選項值,目前**全部都還沒有在實機上驗證過**。來源只有兩個 Android App 的反編譯原始碼(jadx `--deobf`)和 App 內附的資源檔。每一列都標了狀態,三種意思如下:
> - 「靜態分析確認(有程式出處)」:我們讀過程式碼,也有驗證員逐行對過,行號附在表裡。
> - 「僅一般知識(程式裡沒看到)」:根據晶片方案(Novatek/Ambarella)的公開慣例推論,這兩個 App 的程式碼裡找不到。
> - 「有疑點」:程式裡找得到,但驗證員更正過、反編譯結果互相矛盾,或語意只能從呼叫位置猜。
>
> 三種標籤都是「未實機驗證」,Phase 2 接上實機前都只能當假設用。
>
> **例外**:第 0 節列的項目已在 2026-11-15 / 11-16 用實機驗證過(0.1 含核准過的寫入);第 0 節和後面各節衝突時,以第 0 節為準。

## 0. 實機驗證結果(2026-11-15,iPhone a-Shell,`tools/rx5_phone_probe.py`)

原始回應:`fixtures/probe_2026-11-15_phone.txt`。測試時記錄器在錄影中(movie 模式),VF Cam+ 已關閉。全部只送唯讀請求。

**判定:RX5 是 Novatek,走 192.168.1.254 這套(第 3.B / 3.D 節)。** 證據:檔案路徑 `A:\Novatek\Movie\`、`?custom=1&cmd=` 全部回標準 Novatek XML、`8005` 指紋與兩個 App 期望的字串完全相同(所以原廠 App 的開場檢查會過)。

| 項目 | 實測 |
|---|---|
| Port | 80 開、3333 開、8192 開;554(RTSP)**關**、7878 / 8787 關 |
| 回應速度 | 每個指令 < 0.1 秒;3015(10 個檔)0.3 秒 |
| 韌體 `3012` | `DVR52AFHW3_YL_V3.19_TS` |
| 指紋 `8005` | `*LZXA221_935H_V1.05-WZX_456#_MODIFY*May 28 2021, 14:47:57` |

**唯讀指令實測**(✓ = 實機驗證)

| cmd | 回應 | 解讀 | 狀態 |
|---|---|---|---|
| 3016 | `<Status>0</Status>` | heartbeat 正常 | ✓ |
| 3037 | `<Value>1</Value>` | 目前工作模式 = 1(錄影中時的值;其他值的意思未驗證) | ✓(語意部分推論) |
| 3031 `&str=all` | 只有 5 項:1002 PHOTO_SIZE、2002 MOVIE_SIZE(只有 `1920x1080P30_1920x1080P30`)、2005 EV、2007 MOVIE_AUDIO(OFF/ON)、3007 AUTO_POWER_OFF(ON/3MIN/5MIN/10MIN);結尾 `<CHK>B424</CHK>` | **選單裡沒有 2003 循環錄影、2011 G-sensor、2006**,它們只出現在 3014。原廠 App 的設定頁可能因此看不到這幾項(推論) | ✓ |
| 3014 | `<Cmd>/<Status>` 成對、不包 `<Item>`;共 22 組(見下表) | 全部設定目前值 | ✓ |
| 3024 | `<Value>33</Value>` | SD 狀態;33 的意思未知(VD 程式只判斷 `v != 1`) | ✓(語意未知) |
| 2016 | `<Value>31</Value>` | **不是布林**:這段錄影 22:42:31 開始、請求在 22:42:58,很可能是目前這段已錄秒數。3014 裡的 2016=1 才像「錄影中」旗標 | ✓(語意推論) |
| 3017 | `<Value>29629415424</Value>` | 剩餘空間 bytes(≈ 29.6 GB) | ✓ |
| 3019 | `<Value>5</Value>` | 電量等級 5(外接電源時的值) | ✓ |
| 3015 | `<LIST><ALLFile><File>…` 每個檔一組 `<ALLFile>`;欄位 `NAME`、`FPATH`、`SIZE`、`TIMECODE`、`TIME`、`ATTR` | **錄影中、不切 playback 模式也能列檔**(不需要寫入類的 3001);會列出正在錄的檔 | ✓ |

**3014 目前設定值**(值是選項 index;有 ⚠ 的是 3031 選單沒列、對照只能推論)

| cmd | 值 | 推論 |
|---|---|---|
| 2003 循環錄影 ⚠ | 1 | 檔名時間間隔 3 分鐘(`000011` → `000311`),與 VF 資源的 Off/3/5/10 分鐘對照一致 → 1 = 3 分鐘 |
| 2011 G-sensor ⚠ | 0 | 0 可能是關閉或最低;選項表未知,**未驗證** |
| 2006 移動偵測 ⚠ | 0 | 關(推論) |
| 2007 錄音 | 1 | ON(3031 有列) |
| 3007 自動關機 | 0 | `ON`(3031 的 Id 就叫 ON,推測是「不自動關機」) |
| 3028 前後畫面 | 2 | PiP(「1」主、「2」子),對照見第 3.B 節 |
| 2016 / 2001 | 1 / 1 | 錄影中 |
| 其他 | 1002=0、2002=0、2004=1、2005=0、2008=1、2012=1、2020=50、2021=0、2022=8000、2023=0、2024=0、3008=7、3009=0、3033=0 | 未對照 |

**檔案與資料夾**

- 只看到 `A:\Novatek\Movie\`;這次列表**沒有任何 RO / EMR / Event 資料夾的檔案**,全部 `ATTR=32`(FAT archive bit)。鎖檔推測是 `ATTR=33`(0x21 = archive + read-only,與 VD `attr=="33"` 判斷一致),實機還沒看到。
- 檔名 `YYYY_MMDD_HHMMSS_NNNX.TS`:`NNN` 是流水號(前後鏡頭各佔一號),`X` 是 `A` / `B`:A = 前鏡頭、B = 後鏡頭(見 0.1)。
- 每段 3 分鐘約 279 MB / 鏡頭(≈ 12.4 Mbps);兩個鏡頭合計約 11 GB / 小時。
- `TIMECODE` 是 FAT 打包日期時間(高 16 位日期、低 16 位時間),解出來與 `TIME` 完全相同(例:`1377894501` → 2021/01/01 00:03:10)。
- 下載 URL:`http://192.168.1.254` + FPATH 去掉 `A:`、`\` 換 `/`(2026-11-16 實機驗證,見 0.1)。

**時鐘問題(重要)**:檔名 `2021_0101_000011…`、`2021_0101_015645…` 代表錄影開始時記錄器的時鐘是 2021-01-01;`2021_0101_015645_005B.TS` 的 `TIME` 卻是 2026/11/15 19:39:48,下一段 `2026_1115_193949` 起時間才正確。可見 19:39 左右有東西把時鐘校正了(很可能是原廠 App 連線時送的 3005/3006,推論)。也就是:**時鐘會回到 2021-01-01,沒用 App 連過就一直錄成 2021 的檔名**。這可能跟 Phase 3 的「自動刪舊影片」有關(循環刪檔通常依檔名或時間挑最舊的),待 Phase 3 讀卡確認。

**容量**:剩餘 29.6 GB,列出的 10 個檔合計 2.24 GB → 卡大約是 32 GB,而且目前幾乎是空的。

### 0.1 現場測試(2026-11-16 08:08,`tools/rx5_field_test.py --writes`)

原始回應:`fixtures/field_2026-11-16/`(XML、目錄 HTML、MJPEG 截圖、log);完整一組 TS 在 `samples/`(不進 git)。機車停好、電源開著、錄影中;寫入只做了 Cheng 核准的 W1–W5,最後確認 **RECORDING OK、設定跟開始時相同**。

**時鐘**:昨晚斷電一整夜,今早第一段檔名是 `2026_1116_075431`,時間正確 → **RTC 斷電可以保持時間**。之前回到 2021-01-01,最可能是幾天前拆電瓶線造成(推論)。W1 校時前,記錄器時間約慢 8 秒(由 2016 秒數推算,粗估)。

**指令與行為**(✓ = 這次實機驗證)

| 項目 | 實測 | 解讀 / 對 App 的影響 | 狀態 |
|---|---|---|---|
| 3005 / 3006 校時 | 都回 Status 0 | 寫入可用 | ✓ |
| 2003 / 2011 / 2006 / 2004 / 2008 / 2012 寫回原值 | 全部 Status 0、讀回不變、錄影沒停 | 錄影中送設定不會中斷錄影 | ✓ |
| 2011 改 1/2/3、2003 改 0/2/3 | **回 Status 0,但 3014 讀回仍是原值** | 錄影中改設定被靜默忽略。**W6(2026-11-16)證實:先 2001 par=0 停錄,2011 par=1 就生效(3014 讀回 1),改回 0 也生效;之後 2001 par=1 恢復錄影**(3001 par=1 一樣不會恢復)。只測了 2011,其他設定項在 W6 時「未驗證」,W7 補測,見 0.2。原始紀錄 `fixtures/settings_w6_2026-11-16/` | ✓ |
| 3028 par=0/1/2/3 | 都 Status 0,MJPEG 畫面跟著換 | 0 = 只有前(A)、1 = 只有後(B)、2 = 前大 + 後子畫面、3 = 後大 + 前子畫面。子畫面固定在左上角 1/4(640×360 裡的 0,0,320,180,量自實機擷取的模式 2、3 畫面;測試用 `ios/RX5Kit/Tests/RX5KitTests/Fixtures/mjpeg_now.jpg`)。App 的「上前下後」就是從模式 2 切出來的。W7 已量到:串流開著時切換會在同一條連線上直接換、3014 約 0.3 秒就讀回新值(見 0.2)。**未驗證**:會不會影響錄下來的檔案 | ✓ |
| 3001 par=2 | 3037 變 3;3015 照樣能列 | 進 playback | ✓ |
| 3001 par=1 | 3037 變 **0**,沒有自動開錄 | **回錄影模式要再送 2001 par=1** 才會開錄;App 的恢復流程要兩步 | ✓ |
| 3031 `&str=任何值` | 一律回同樣 5 項,只有 `<CHK>` 不同 | `str` 不影響選單內容;2003 / 2011 的選項表拿不到 | ✓ |
| 3031 不帶 str | `<Cmd>3014</Cmd><Status>-21</Status>` | 錯誤 | ✓ |
| 2009 | `8545` | 剩餘可錄秒數:27.36 GB ÷ 8545 秒 ≈ 3.2 MB/s = 兩鏡頭合計位元率 | ✓(語意推論,數字吻合) |
| 2019 | `MovieLiveViewLink` 與 `PhotoLiveViewLink` 都是 `http://192.168.1.254:8192` | **即時畫面只有 MJPEG 8192**;送了 2019 或進 playback 後 554 仍然關閉,這台沒有 RTSP | ✓ |
| 3029 | `<SSID>SNJRX</SSID>` + 密碼 | 回應含 WiFi 密碼,App 不顯示、不記 log | ✓ |
| 4001 縮圖 | `<Status>-3</Status>` | **TS 沒有內建縮圖**;App 要自己抓檔頭解一張(見下) | ✓ |
| TCP 3333 | 連得上,但整個測試(停錄、開錄、切模式)**一個 byte 都沒收到** | 這版韌體不主動推播(或要先註冊,未知);App 用輪詢 3016 / 2016 | ✓ |
| 回應延遲 | 3016 連打 20 次:min 18 / avg 23 / max 32 ms | | ✓ |

**MJPEG(8192)**:`multipart/x-mixed-replace;boundary=arflebarfle`,每張 640×360、約 6 KB;400 KB 約 64–69 張。前一條連線剛關就馬上再連會被斷(`RemoteDisconnected`),稍等再連就正常 → 推測同時只接受一個用戶端,App 重連要退避。fps 這次沒量到。

**8192 回單張 JPEG(2026-11-16 App 實測,條件『未驗證』)**:iPhone App 用 URLSession 預設 header 連 8192,錄影中、原廠 App 沒開,一連就拿到 `Content-Type: image/jpeg`(單張),不是 multipart。同一支手機用 Python urllib 連卻拿到串流 → 推測記錄器看 request header 決定回什麼(User-Agent、Accept-Encoding 或 Connection 其中之一,**未驗證**)。第 1 輪(7 種 header)、第 2 輪(raw socket:keep-alive、和 port 80 同時、0.1 秒重連)**全部拿到 multipart,單張重現不出來**;第一條沒關又開第二條時,第二條是**空回應**(連線被關,不是單張)。紀錄 `fixtures/live_probe_2026-11-16/`。RX5Kit 照 Python 送 `User-Agent: Python-urllib/3.12`、`Accept-Encoding: identity`、`Connection: close`,收到單張時當快照每 0.5 秒重要一次。`tools/rx5_live_probe.py` 逐一換 header 測。原廠 App 開畫面前會送 2015 par=1(見下方表格),這條還沒核准,沒測。

**檔案伺服器(HFS `hfs/1.00.000`)**

- 下載 URL `http://192.168.1.254` + FPATH(去 `A:`、`\` 換 `/`)✓。`Accept-Ranges: bytes`、HEAD 有 `Content-Length`、Range 中段與檔尾都回 206 ✓ → 可續傳、VLC 可拖時間軸。
- 下載速度約 **1.2 MB/s**(279 MB 一段約 4 分鐘)。
- **同時兩條下載不行**:同時抓 A、B,一條拿到 8 MB(1.31 MB/s),另一條只拿到 128 bytes(內容沒存到)。heartbeat 在下載中照樣 40 ms 回。→ App 下載要排隊一次一個;前後並排同步播放要下載到手機後再播,不能兩路同時從記錄器串流(推論)。
- 正在錄的檔也能讀,但 `Content-Length` 是 8388608(預先配置的大小),不是實際長度 → App 不要播或下載流水號最大的那一組。
- ⚠ **目錄頁有刪除連結**:`/Novatek/Movie/` 每個檔都附 `…TS?del=1`,根目錄有 `/CardStatus.txt?del=1`,還有上傳表單。**GET `?del=1` 很可能直接刪檔(未驗證,不准測)**。App 不可以抓目錄頁或預先載入連結。
- 根目錄:`LOG/`、`CardStatus.txt`(0 B)、`NOVATEK/`、`System Volume Information`。`/Novatek/RO/`、`/Novatek/EMR/`、`/Novatek/Photo/`、`/DCIM/` 都是空的;22 個檔全部 `ATTR=32`(沒有鎖檔)。

**TS 內容**(`2026_1116_080736_019B/020A.TS`,62.3 秒,約 12.4 Mbps)

- 視訊 H.264 High 1920×1080 30fps(PID 0x200);音訊 AAC-LC 32 kHz 單聲道(PID 0x201);另有兩條不明資料流 PID 0x300 / 0x301(可能是 GPS 或 G-sensor 資料,**未驗證**,這台沒接 GPS)。
- GOP 0.5 秒(每 15 張一個 I-frame)→ 只抓檔頭 256 KB 就能解出縮圖。
- `ffmpeg -c copy` 轉 MP4(只帶視訊 + 音訊)0.1 秒完成,長度不變 → 不用重新編碼。
- A 和 B 的 `start_time` 相同(0.0333)、影片內浮水印時間在同一秒(`SNJ RX5 2026/11/16 08:07:55`)→ 同一組 A/B 從同一時間點開始,並排播放用同一個起點對齊即可。
- **A = 前鏡頭、B = 後鏡頭**(2026-11-16 Cheng 對照停車方向確認)。兩個畫面都很霧(鏡頭髒或有水氣)。

**錄影分段**:3 分鐘一段(2003=1)。`017/018` 在 08:06:02 結束、`019/020` 08:07:36 才開始,中間空 94 秒(推測是停車熄火又開);W3 切 playback 時 `019/020` 被切斷成 62 秒,開錄後從 `021/022` 開始。

**容量**:卡約 32 GB(剩 27.36 GB + 22 個檔 5.13 GB)。兩鏡頭合計約 11.5 GB / 小時,剩下的空間大約再錄 2.4 小時就會滿。

**出處路徑縮寫**(行號是 jadx 輸出的行號)

| 縮寫 | 實際路徑(相對專案根目錄;反編譯產出不在 repo 內) |
|---|---|
| `VF:` | `out_vfcam/sources/`(VF Cam 1.1.12,`com.lzx.camera`) |
| `VFres:` | `out_vfcam/resources/` |
| `VD:` | `out_vdcam/sources/`(VD Cam 1.17,`com.lzx.camera.v2`) |
| `VDres:` | `out_vdcam/resources/` |

---

### 0.2 W7:其餘設定與串流中切換(2026-11-25 08:05,`tools/rx5_settings_test2.py --writes`,錄影中開始)

原始紀錄:`fixtures/settings_w7_2026-11-25/`。流程與 W6 相同:停錄 → 逐項改再改回 → 總檢查 → 恢復錄影。結果最後 RECORDING OK、所有設定回到開始時的值。

| 項目 | 停錄後的結果 | 狀態 |
|---|---|---|
| 2003 循環錄影 1 → 2 | 3014 讀回 2,改回 1 也生效 | ✓ 只試了 1 ↔ 2;3 沒試;0(關閉循環)刻意不試 |
| 2007 錄音 1 → 0 | 讀回 0,改回生效 | ✓ |
| 2008 日期浮水印 1 → 0 | 讀回 0,改回生效 | ✓ |
| 2012 開機錄影 1 → 0 | 讀回 0,改回生效 | ✓ |
| 2006 移動偵測 0 → 1 | 讀回 1,改回生效 | ✓ |
| 3007 自動關機 0 → 3 | 讀回 3,改回生效 | ✓ 1、2 沒試(**未驗證**,選項來自裝置 3031 選單);3 = 10 分鐘是**推測** |
| 2004 WDR 1 → 0 | Status 0,但**停錄後仍讀回 1**,被忽略 | ✓ 這台不接受,App 不開放 |
| 2011 G-sensor | W6 驗證過 0 ↔ 1;2、3 沒在停錄下試過(**未驗證**)。標籤 關 / 低 / 中 / 高 是**推測** | |
| 3028 串流中切換 | 連線開著時 par=0:Status 0,3014 在 0.3 秒內(讀 1 次)讀回 0;同一條連線切換前 21 張、切換後 93 張,沒有被關 → **不用重連串流**,畫面在同一條連線上直接換 | ✓ |

**恢復流程(W6、W7 共 2 次,約 15 秒)**:2001 par=0 → 約 7 秒內 3037 變 0、3014.2016 變 0 → 寫設定,3014 在 0.3–1 秒內讀回新值 → 3001 par=1(3037 仍是 0,2016 秒數不動)→ 等 3 秒 → 2001 par=1 → 3037 = 1、3014.2016 = 1、2016 秒數增加。兩次都在第一輪就恢復。App 的 `RX5Client.changeSetting` 照這個順序,恢復段照 `tools/rx5_field_test.py` 的 `ensure_recording` 逐輪做(60 秒預算)。

## 1. 摘要

| App | 後端 | 相機 IP | Port | 程式裡是否用得到 |
|---|---|---|---|---|
| VF Cam 1.1.12 | type 1:Ambarella「AmbaCamera」(`VF:p184x4/C2862e`) | 192.168.42.1 | TCP 7878(JSON 控制)、TCP 8787(檔案資料)、HTTP 80、RTSP `rtsp://192.168.42.1/live` | **用不到(dead code)**:整個程式碼都沒有 `new C2862e` |
| VF Cam 1.1.12 | type 2:Novatek 式「LYCamera」(`VF:p023c5/C0700d`、`C0701e`、`com/lzx/camera/p026ly/LYCameraApi`) | 192.168.1.254 | HTTP 80(`/?custom=1&cmd=`)、TCP 3333(推播,只讀)、RTSP 554、HTTP MJPEG 8192 | **用得到**,而且是 VF Cam 唯一能用的後端 |
| VF Cam 1.1.12 | type 3:192.168.100.1 | 192.168.100.1 | — | **沒有實作**:偵測到之後只跳「Oh...」toast |
| VD Cam 1.17 | chip 5「Ly」Novatek 式(`VD:p019b8/C0407a`、`C0414h`) | 192.168.1.254 | HTTP 80、RTSP 554、HTTP 8192(**沒有** TCP 3333) | 用得到 |
| VD Cam 1.17 | chip 1「None」stub(`VD:p243x7/C2333e`) | — | — | 每個方法都回空值 |
| VD Cam 1.17 | 除錯用 URL `http://192.168.1.1/mnt/mmc/Normal/ch0/REC…ts` | 192.168.1.1 | HTTP 80 | 只出現在沒有任何地方啟動的測試 Activity |

**App 怎麼選後端**

- **VF Cam**:`AbstractC2923j.m14492H` 讀 `DhcpInfo.serverAddress`,沒有值就改讀 gateway(`VF:p065h5/C1657f.java:76-83`),再依 IP 設 type:42.1 → 1、1.254 → 2、100.1 → 3(`VF:p191y4/AbstractC2923j.java:122-140`)。factory `C2921h.m14486c` 只在 type==2 時建 `C0700d`(`VF:p191y4/C2921h.java:33-36`、`AbstractC2923j.java:143-146`)。其他 type 一律是 `CamConnectionActivity` 顯示「Oh...」(`VF:com/lzx/camera/CamConnectionActivity.java:50-56`)。
- **VD Cam**:`CaseManager.m3712b` 一樣讀 DHCP server 或 gateway,只有等於 `"192.168.1.254"` 才回 5,其他都回 1(`VD:<廠商套件路徑>/.java:107-156`)。5 → `new C0407a(0)`,其餘 → stub(`CaseManager.java:41-46, 165-183`)。enum 裡還有 2 MStart、3 AllwV5、4 Icatch(`VD:p011b/C0361b.java:62-76`),但沒有對應的實作。

**兩個 App 都檢查韌體指紋**:cmd 8005 回傳的 `<String>` 必須以 `*LZXA221_935H_V1.05-WZX_456#_MODIFY*` 開頭,否則拒絕連線(`VF:p023c5/C0700d.java:824-832`、`VD:p019b8/C0407a.java:1734-1750`)。

> 注意:使用者實際用的「VF Cam+」跟我們拆的這兩個 App 是同一家廠商的不同 App。RX5 可能用了這兩個 App 都沒收錄的後端或指紋字串。

---

## 2. 晶片方案判斷

### 2.1 各後端

| 後端 | 判斷 | 依據 |
|---|---|---|
| VF type 1 | **Ambarella**(A7L / A12 系列) | jadx 保留的原始檔名:AmbProtocol、AmbCommand、AmbaCamera、AmbaCamResponse、AmbaDevModel(`VF:p184x4/C2859b.java:19`、`C2858a.java:8`、`C2862e.java:47`、`C2861d.java:8`、`C2863f.java:4`)。JSON key 是 `msg_id/token/type/param/rval`(`C2858a.java:21-51`、`C2861d.java:27-41`)。控制走 TCP 7878、資料走 8787(`C2859b.java:48,61`;`VF:p033d5/C1388e.java:443`)。開 session 用 msg 257(`C2859b.java:99-115`)。會比對 `chip=="a7l"`(`C2859b.java:149-158`)。路徑用 `/tmp/fuse_d`、`/tmp/SD0`(`C2862e.java:1195,1204`)。有型號常數 `SJCAMSJ8PRO`、`SJCAMM50`(`C2862e.java:52-55`)。msg_id 編號與公開 Ambarella 協定一致,這一點是一般知識。「程式碼源自 SJCAM 運動相機 App」是推測(依型號常數與一般知識),程式裡只有型號常數 `SJCAMSJ8PRO`、`SJCAMM50`,沒有其他 SJCAM 出處。 |
| VF type 2 | **Novatek CarDV「WiFiApp」式 HTTP API**。這是依協定形狀做的判斷,程式碼沒有寫出 SoC 型號 | `GET /?custom=1&cmd=N[&par|&str]`(`VF:com/lzx/camera/p026ly/LYCameraApi.java:16-26`)。XML 回應用 `<Cmd>/<Status>/<Value>/<String>`(`VF:p023c5/C0698b.java:24-74`)。路徑是 `A:\`(`C0700d.java:630,1194`)。3031 選單、3014 狀態、2019 live 連結、`:8192`、`:554`、TCP 3333(`C0700d.java:772-776,813,876,1100`;`C0701e.java:24-27`)。資源裡的通知名稱是 `WIFIAPP_RET_*`(`VFres:assets/caparams/LZXCAM:11-56`)。這些名稱和編號屬於 Novatek,是一般知識。`"chip": 2`(`LZXCAM:63`)沒有任何程式讀取。`935H`、`935K`(`C0700d.java:829`、`VF:com/lzx/camera/App.java:18`)是廠商的板子或韌體代號,不是晶片名。 |
| VF type 3 | **無法判斷** | 192.168.100.1 只出現在 `VF:p191y4/AbstractC2923j.java:133`。兩個 App 的 sources、resources 和 .so 都找不到其他 `192.168.100`。 |
| VD chip 5 | **Novatek 式**(依據同 VF type 2) | `custom=1&cmd=`(`VD:p019b8/C0414h.java:829,877`)。回應必須以 `<?xml` 開頭並帶 `<Status>`(`VD:p011b/C0363d.java:1334-1347`)。路徑是 `A:\`(`VD:p019b8/C0410d.java:101`)。預設串流是 `rtsp://192.168.1.254:554/xxx.mp4` 和 `http://192.168.1.254:8192`(`C0414h.java:1328-1332`)。 |
| VD 192.168.1.1 除錯 URL | **無法判斷**。屬於另一套 Linux 式 DVR 韌體(掛載點 `/mnt/mmc`) | 只有一行字串 `VD:p105j6/ViewOnClickListenerC1249b.java:63`。若猜 MStar/SigmaStar 或 Allwinner,只是從沒用到的 enum 名稱推的一般知識,信心低。 |
| 晶片名稱搜尋範圍 | 程式碼沒有寫出 SoC 型號 | 在兩個 App 的 sources、resources、.so 全部 grep `novatek`/`nvt`/`ambarella`/`sigmastar`/`mstar`/`allwinner`/`icatch`/`hisilicon`/`jieli`,只有誤判(字串碰巧包含)和 enum 名稱 MStart / Icatch(`VD:p011b/C0361b.java:62-76`)。「程式碼沒有寫出 SoC 型號」的結論不變。 |
| 原生函式庫 | 沒有任何裝置控制協定 | 兩個 App 的 .so 都找不到 SoC 廠商名稱,也找不到 `custom=`、`msg_id`。`libmp4Parser-lib.so` 有 `parseTS`、`parseTSGPSKey`:錄下來的 .TS 檔內嵌 GPS/RMC 資料,App 會解碼。 |

### 2.2 SNJ RX5 最可能落在哪一個後端

**最可能:Novatek 式 HTTP(192.168.1.254,VF type 2 / VD chip 5)**,信心中等。理由:

1. VF Cam 1.1.12 只有這一個後端能動(第 1 節)。如果「VF Cam+」跟 VF Cam 是同一系列,RX5 被連上的機率最高的就是這條路。
2. 錄 TS 這一點兩邊程式都對得上:兩個 App 都把 `.ts` 當影片處理(`VF:p023c5/C0700d.java:615`、`VF:com/lzx/camera/model/MediaModel.java:196-203`、`VD:p019b8/C0410d.java:93-99`)。Novatek CarDV 錄 TS 是常見做法(一般知識)。
3. 雙鏡頭:這個後端有 cmd 3028(切換 live 畫面 0..3),UI 上有 front / rear / PiP 的切換說明(`VDres:assets/helper_en/helper_en.html:518`;`VF:com/lzx/camera/widget/player/SStreamPlayer.java:271-292`)。
4. 有鎖檔分類:VF 依路徑含「ro」判斷(`C0700d.java:617-618`),VD 依 `attr=="33"` 判斷(`VD:p019b8/C0410d.java:60`)。

**風險和反證**

- 8005 指紋綁死一塊特定板子(`LZXA221_935H`)。RX5 韌體 3.17+ 不一定回這個字串。如果回的不是,代表 VF Cam+ 裡還有我們沒看到的分支或白名單。
- VD Cam 的除錯 URL `http://192.168.1.1/mnt/mmc/Normal/ch0/REC20210302-093143-281.ts` 也是「TS + 通道資料夾」格式,很像雙鏡頭行車記錄器。廠商顯然接觸過這類 192.168.1.1 韌體,只是這兩個 App 都沒有它的控制程式。RX5 是這種的可能性不能排除(有疑點)。
- Ambarella(192.168.42.1)在 VF Cam 1.1.12 是 dead code,而且 Ambarella 的 caparams 檔也沒有附,最不可能。

### 2.2.1 使用者行車記錄器的 SSID

使用者的行車記錄器 SSID 是 `SNJRX<12 位 hex>`,尾端 12 個 hex 字元是 MAC,OUI `0C:CF:89` 屬於深圳市必聯電子(Shenzhen Bilian Electronic,WiFi 模組廠,一般知識:通常是 Realtek 方案)。這只說明 WiFi 模組廠商,**不能判斷主 SoC**。兩個 App 都不依 SSID 過濾,後端只由 gateway IP 決定(見第 1 節)。gateway IP 仍待使用者提供。

### 2.3 Phase 2 一次分辨的觀察(依序,全部唯讀)

| # | 觀察 | 判讀 |
|---|---|---|
| 1 | 手機或電腦連上 RX5 AP 後的 DHCP server / gateway IP | `192.168.1.254` → Novatek 式;`192.168.42.1` → Ambarella;`192.168.1.1` → `/mnt/mmc` 那類韌體;`192.168.100.1` → 兩個 App 都沒有實作 |
| 2 | 只對下列 port 做 TCP connect(連上就關,不送資料):80、554、3333、8192、7878、8787 | 80 + 3333 + 554 → Novatek(3333 只有 VF Cam 用);7878 + 8787 → Ambarella |
| 3 | `GET http://<ip>/?custom=1&cmd=3012` | 回 `<?xml…><Function><Cmd>3012</Cmd><Status>0</Status><String>…` → Novatek 式成立,同時拿到韌體字串、`<ProNo>`、`<ENCAP>`、`<ProModel>`、`<Version>`、`<ForceRtsp>` |
| 4 | `GET http://<ip>/?custom=1&cmd=8005` | 看最後一個 `<String>` 是否以 `*LZXA221_935H_V1.05-WZX_456#_MODIFY*` 開頭:是 → VF Cam / VD Cam 都會接受;否 → VF Cam+ 有別的白名單 |
| 5(只限 42.1) | TCP 7878 送 `{"msg_id":257,"token":0}` | 回 `{"rval":0,"msg_id":257,"param":<int>}` → Ambarella 確認 |
| 6(只限 1.1) | `GET http://192.168.1.1/` 和 `/mnt/mmc/` | 有目錄列表 → 證實是 `/mnt/mmc` 韌體(僅一般知識) |

---

## 3. 各後端細節

### 3.A VF Cam type 1:Ambarella(192.168.42.1,dead code)

**可達性**:沒有任何地方實例化 `C2862e`,唯一的建構子在 `VF:p184x4/C2862e.java:579`。factory 只建 `C0700d`(`VF:p191y4/C2921h.java:29-38`)。`assets/caparams/` 只有 `LZXCAM`,沒有 Amba 型號用的設定檔,所以就算建起來也會在 `m14508Y` 拿到 null(`C2862e.java:343-360`)。VD Cam 沒有 Ambarella 後端。

**連線方式**

- **控制**:`java.net.Socket`,`setTcpNoDelay(true)`,`connect(192.168.42.1:7878, 5000ms)`(`VF:p191y4/C2925l.java:126-129`)。第一次送指令時才連(`C2925l.java:245-262`)。送出時直接寫 JSON 字串,沒有分隔符、換行或長度前綴(`C2925l.java:177-194`)。讀取用 5120 字元的 buffer(`C2925l.java:154-172`)。
- **請求格式**:`{"msg_id":<int>,"token":<int>[,"type":"…"][,"param":"…"]}`(`VF:p184x4/C2858a.java:21-51`)。
- **Session**:token==0 時,**每一次** send 都會先送一個 `{"msg_id":257,"token":0}`,真正的指令先排隊。收到 `rval==0` 的 257 回應後,把 param 存成 token,再重送佇列(`C2859b.java:99-115, 280-295, 76-84`)。驗證員補充:佇列重送後沒有清掉(只在 `m14149l` 清,`:240-244`),之後再收到 257 會整串重送一次。程式不送 258,也不續期 token。
- **回應**:用 `{`/`}` 邊界把分段的資料黏回去,遇到 `}{` 就切開(`C2859b.java:174-196, 87-98`)。`rval==0` 代表成功(`AbstractC2922i.java:34-35`)。回應只靠 msg_id 和計數器對應到 callback(`VF:p191y4/C2920g.java:97-117, 136-150`)。每個請求逾時 15 s(`C2859b.java:51,65`)。
- **Heartbeat**:沒有專用指令。預覽畫面每 15 s 送一次 msg 13 查電量,等於兼做 keepalive(`VF:p191y4/HandlerC2914a.java:97-115`)。
- **檔案通道**(只限 SJ8PRO/M50):先送 261 TCP,收到 rval 0 再送 1285,1285 回應到了才開 `Socket(192.168.42.1, 8787)` 讀 raw bytes(`VF:p033d5/C1385b.java`、`C1388e.java`)。其他型號用 HTTP GET 下載。

**指令表**

| 用途 | 請求 | 參數 | 回應 | 寫入? | 出處 | 狀態 |
|---|---|---|---|---|---|---|
| 開 session / 取 token | `{"msg_id":257,"token":0}` | token 固定 0;沒有 token 時每次 send 都會自動先送一次 | `{"rval":0,"msg_id":257,"param":<int>}` | 否(session 狀態) | `VF:p184x4/C2859b.java:99-115, 280-295, 76-84` | 靜態分析確認(有程式出處) |
| 裝置資訊 | `{"msg_id":11,"token":N}` | 無 | JSON。`chip=="a7l"` → A7,用 `api_ver` 當型號;否則 A12,型號 = brand+model。型號是 SJCAMSJ8PRO/M50 時開 SJ8PRO 模式。解析失敗退回 chip A12 / model ABA12 | 否 | `C2862e.java:1180, 451-474`;`C2859b.java:140-170` | 靜態分析確認(有程式出處) |
| 讀 camera_mode | `{"msg_id":1,"type":"camera_mode","token":N}` | 程式只查這一個 key | param = 模式字串:normal_capture=0、timelapse_video=3、timelapse_photo=4、burst_capture=5,其他=1 | 否 | `C2862e.java:1180, 420-436, 588-611` | 靜態分析確認(有程式出處) |
| 錄影時間 / 是否錄影中 | `{"msg_id":515,"token":N}` | 無 | param = 秒數,>0 視為錄影中;不是 int 時靜默忽略 | 否 | `C2862e.java:1180, 404-415` | 靜態分析確認(有程式出處) |
| 讀全部設定 | `{"msg_id":3,"token":N}` | 無 | `param:[{"key":"val"},…]` | 否 | `C2862e.java:381-388`;`C2859b.java:215-235` | 靜態分析確認(有程式出處) |
| 讀單一設定的選項 | `{"msg_id":9,"param":"<key>","token":N}` | key 來自 caparams;Amba 型號沒有附 caparams,實際不會跑 | `{"param":"<key>","options":[…]}` | 否 | `C2862e.java:641-658, 494-513`;`C2859b.java:198-213` | 有疑點(要有 caparams 才會執行) |
| 改設定 | 依序:`{"msg_id":260}` → `{"msg_id":2,"type":"<key>","param":"<val>"}` → `{"msg_id":259,"param":"none_force"}`(都帶 token) | 260 失敗或逾時照樣送 2;2 有任何回應就送 259,2 逾時則不送 259 | rval==0 才把值存到本機 | 是 | `C2862e.java:1037-1045, 107-162, 929-934`;`VF:p198z4/AbstractC2985f.java:9-11` | 靜態分析確認(有程式出處) |
| 切模式 | `{"msg_id":2,"type":"camera_mode","param":"<normal_capture|timelapse_video|timelapse_photo|burst_capture|normal_record>"}` | 只有 isAmba12 會送。index 2 在任何型號都不送 camera_mode(SJ8PRO 改送 2051,其他型號什麼都不送)。SJ8PRO 在 playback 中只送 2052 | rval | 是 | `C2862e.java:1126-1160` | 靜態分析確認(有程式出處) |
| 快速設定 | 同「改設定」三步驟 | 用目前模式的快速設定項目;index 超出範圍時靜默返回 | rval | 是 | `C2862e.java:1162-1172` | 靜態分析確認(有程式出處) |
| 拍照 | `{"msg_id":769,"token":N}` | 模式 0/4/5 | rval;之後收到 param 為 null 的 769 會刷新 UI | 是 | `C2862e.java:1053-1063, 1225-1227` | 靜態分析確認(有程式出處) |
| 開始錄影 | `{"msg_id":513,"token":N}` | 非拍照模式且目前沒在錄影 | rval;隨後收到 msg 7 通知 | 是 | `C2862e.java:1057-1062` | 靜態分析確認(有程式出處) |
| 停止錄影 | `{"msg_id":514,"token":N}` | 錄影中按快門 | rval | 是 | `C2862e.java:1060` | 靜態分析確認(有程式出處) |
| 電量(每 15 s) | `{"msg_id":13,"token":N}` | 不掛 callback | param = 百分比,或 `type=="adapter"`(外接電源) | 否 | `C2862e.java:980-984, 613-638, 1223-1224` | 靜態分析確認(有程式出處) |
| 格式化 | `{"msg_id":4,"param":"C"}`(A12)/ `"param":""`(A7) | — | rval | 是 | `C2862e.java:1230-1234` | 靜態分析確認(有程式出處) |
| 回復原廠設定 | `{"msg_id":2,"type":"default_setting","param":"on"}` | 前後不包 260/259 | rval | 是 | `C2862e.java:969-973` | 靜態分析確認(有程式出處) |
| 關機 | `{"msg_id":12,"param":"cam_off"}` | 只有 CamControlSJ8ProActivity 呼叫 | 不掛 callback | 是 | `C2862e.java:1047-1051` | 有疑點(「關機」是依呼叫位置和一般知識推的) |
| 刪檔 | `{"msg_id":1281,"param":"/tmp/SD0/AMBA/<dir>/<file>"}`(A12)/ `"/tmp/fuse_d/DCIM/100MEDIA/<file>"`(A7) | 把所有「SD」換成「SD0」(全域替換,檔名含 SD 會壞) | rval | 是 | `C2862e.java:1189-1206` | 靜態分析確認(有程式出處) |
| 列檔(A7/A12) | `GET http://192.168.42.1/SD/AMBA/` 再逐一進子資料夾(A12);`GET /DCIM/100MEDIA/`(A7) | 用 regex 抓 HTML;A7 每個檔多送一次 GET 讀 Last-Modified | HTML 目錄 | 否 | `C2862e.java:236-269, 842-917, 660-691` | 靜態分析確認(有程式出處) |
| 列檔(SJ8PRO) | `{"msg_id":2049,"token":N}` | 結果會快取 | `{"param":["name,thumb,?,size",…]}` | 否 | `C2862e.java:1078-1119` | 有疑點(SJCAM 自訂指令,語意從呼叫位置推) |
| 進入 / 離開 playback | `{"msg_id":2051}` / `{"msg_id":2052}` | 只限 SJ8PRO | 不等回應 | 是(模式) | `C2862e.java:1128-1147, 1247-1268` | 有疑點(同上) |
| 設定 client 資訊 | `{"msg_id":261,"type":"TCP","param":"<手機 IP>"}` | 失敗就靜默停止 | rval==0 → 接著送 1285 | 否 | `C2862e.java:1236-1239`;`VF:p033d5/C1385b.java:182-191` | 靜態分析確認(有程式出處) |
| 取檔(8787) | `{"msg_id":1285,"param":"/tmp/SD0/DCIM/100MEDIA/<file>"}`,收到回應後開 TCP 8787 | 重試時**整組 261 + 1285 重送**,最多 3 次 | 回應帶 `size`;讀到 msg 7 `get_file_complete`(含 md5)為止 | 否 | `C1385b.java:160-171, 293-311, 121-139`;`C1388e.java:200-225, 441-465` | 靜態分析確認(有程式出處) |
| HTTP 下載 | `GET <檔案 URL>` | connect timeout 30 s,必須回 200 | 檔案內容 | 否 | `VF:p049f5/C1503e.java:221-238`;`VF:p033d5/RunnableC1386c.java:71-73` | 靜態分析確認(有程式出處) |
| Live view | `rtsp://192.168.42.1/live` | 改設定後送 259 重啟串流 | RTSP(libVLC) | 否 | `C2862e.java:944-948` | 靜態分析確認(有程式出處);port 554 是一般知識 |
| 非同步通知 | 相機主動送 `{"msg_id":7,"type":"<event>",…}` | start_video_record、video_record_complete、STORAGE_RUNOUT、get_file_complete 等 | 對應到 UI 事件 | 否 | `C2862e.java:700-825, 1208-1228` | 靜態分析確認(有程式出處) |

**檔案結構**:A12 是 `http://192.168.42.1/SD/AMBA/<YYMMDD…>/`;A7 是 `/DCIM/100MEDIA/`;SJ8PRO 是 `/SD/DCIM/100MEDIA/`。依副檔名分類,.mp4/.mov/.ts 算影片(`VF:com/lzx/camera/model/MediaModel.java:196-203`)。沒有前後鏡頭、鎖檔或事件資料夾的處理。

**串流 / 縮圖**:RTSP `/live`。SJ8PRO 的縮圖 = 檔名去掉 `MP4` 再接 2049 的 field[1];非 MP4 的檔案直接拿檔案 URL 當縮圖。

### 3.B VF Cam type 2:Novatek 式「LYCamera」(192.168.1.254)

> 原本分析的 B(Novatek)、C(LY)、F(資源)三份講的是同一個後端:`C0700d` 就是 LYCamera。以下合併整理。

**連線方式**

- **HTTP 指令**:Retrofit,baseUrl `http://192.168.1.254/`,connect 5 s、read 10 s(`VF:p023c5/C0701e.java:44`)。三種形狀:`GET /?custom=1&cmd=N`、`&par=<Object>`、`&str=<String>`(`VF:com/lzx/camera/p026ly/LYCameraApi.java:16-26`)。`@Query` 會做 URL encode,所以 `str` 裡的反斜線會被百分比編碼(驗證員依 Retrofit 預設行為推論,沒有逐字確認)。沒有 header、cookie 或 token。
- **回應**:在 `<Cmd>`、`<Status>`(預設 -1)、`<Value>`、`<String>` 標籤之間取字串(`VF:p023c5/C0698b.java:24-90`),`Status==0` 代表成功(`VF:p191y4/AbstractC2922i.java:34-36`)。列表類的回應用 XmlPullParser(`C0700d.java:599-786`)。
- **連線順序**(`C0700d.java:810-924`):
  1. `3031&str=all`:至少要有 3 個 `<Name>`,而且前三個必須是 `PHOTO_SIZE, MOVIE_SIZE, EV`
  2. `8005`:檢查指紋
  3. `3012`
  4. `2019`
  5. `3001&par=1`
  6. `3024`;有卡才送 `2016`
  7. `3014`
  8. 載入 caparams/LZXCAM
  9. 再送一次 `3031&str=all` 填選項
  10. `3005` / `3006` 校時(**會寫入**)
  11. `3017`
- **Heartbeat**:沒有專用指令。預覽畫面每 15 s 送一次 3019(`VF:p191y4/HandlerC2914a.java:97-115`)。3016 在這個 App 裡找不到。
- **推播**:`C2925l("192.168.1.254", 3333, 100000)`,只收不送,settings list 不是 null 才會開(`C0700d.java:1098-1104`;`VF:p191y4/C2925l.java:134-136`)。每次 read 收到的資料各自解析,訊息被切成兩次 read 就會掉(`C0700d.java:1109-1153`)。
- **下載**:`HttpURLConnection` GET,沒有 Range,一次下載一個檔(`VF:p033d5/RunnableC1386c.java:71-244`、`C1384a.java:148-162`)。

**設定值的語意**:選項標籤來自裝置的 3031 回應(`<Item><Cmd>N</Cmd>…<Id>label</Id>`,由 `m4254S0` 解析)。**par = 該選項在 `<Id>` 列表裡的 0-based 位置**(`VF:p191y4/C2924k.java:105-133`;`C0700d.java:651-683, 886-895`),不是 `<Index>` 元素。開關類送 `1`/`0`(`VF:com/lzx/camera/CamSettingsActivity.java:220-226`)。3004/3010/3011/3017/3012 這五項不被 3031 覆蓋。覆蓋後清單是空的項目會被移除,type -1 除外(`C0700d.java:896-905`)。en/ja 範本裡 2003、2006 本身有預設清單,所以 3031 沒列它們也會留著;cn/zh 範本的清單是空的。目前值從 3014 讀。

**指令表**

| 用途 | 請求 | 參數 | 回應 | 寫入? | 出處 | 狀態 |
|---|---|---|---|---|---|---|
| 選單定義 | `GET /?custom=1&cmd=3031&str=all` | 連線時送兩次 | XML `<Item><Cmd/><Name/>…<Id/>`;前三個 Name 必須是 PHOTO_SIZE/MOVIE_SIZE/EV | 否 | `C0700d.java:813-823, 886-905, 651-682, 706-724` | 靜態分析確認(有程式出處) |
| 韌體指紋 | `GET /?custom=1&cmd=8005` | 3031 檢查通過後才送 | **最後一個** `<String>` 必須以 `*LZXA221_935H_V1.05-WZX_456#_MODIFY*` 開頭 | 否 | `C0700d.java:824-832, 685-703` | 靜態分析確認(有程式出處);8005 不在公開 Novatek 指令表(一般知識) |
| 韌體版本 / 型號 | `GET /?custom=1&cmd=3012` | 無 | `<String>` 是版本字串;只要有一行以 `<String>` 開頭,型號 key 就是 `LZXCAM`(XML 縮排或整段一行就不會成立 → NPE);`<ProNo>6700</ProNo>` → 關聲音;`<ENCAP>1</ENCAP>` → 隱藏模式頁籤 | 否 | `C0700d.java:833-852`;`C0698b.java:78-90`;`VF:p006a5/C0042b.java:31-41, 74-88` | 靜態分析確認(有程式出處) |
| Live view 連結 | `GET /?custom=1&cmd=2019` | 無 | `<MovieLiveViewLink>` 存為 RTSP、`<PhotoLiveViewLink>` 存為 HTTP;缺標籤就存空字串;兩者相同且非空 → 一律用 MJPEG | 否 | `C0700d.java:848-851, 759-786` | 有疑點(caparams 把 2019 標成「Videolapse」設定,`VFres:assets/caparams/LZXCAM:96-102`) |
| 切模式 | `GET /?custom=1&cmd=3001&par=<0|1|2>` | 0 拍照、1 錄影(連線時送)、2 playback(打開媒體列表時送);回到控制畫面時會再送 0/1 | Status 0;par=2 時不刷新串流 | 是 | `C0700d.java:1157-1162, 130-149`;`CamControlActivity.java:514, 884-895`;`MediaListActivity.java:271-274` | 靜態分析確認(有程式出處) |
| 開始 / 停止錄影 | `GET /?custom=1&cmd=2001&par=<1|0>` | 模式不是 0 時才送;par = !快門狀態 | Status 0;失敗 → 事件 16 | 是 | `C0700d.java:1073-1076, 486-520` | 靜態分析確認(有程式出處) |
| 拍照 | `GET /?custom=1&cmd=1001&par=0` | 模式 0 | Status 0 | 是 | `C0700d.java:1073-1076, 489-502` | 靜態分析確認(有程式出處) |
| SD 狀態 | `GET /?custom=1&cmd=3024` | 無 | `<Value>` 0 = 沒卡;1/17/33 = 有卡;其他值兩個分支都不進 | 否 | `C0700d.java:854-875` | 靜態分析確認(有程式出處) |
| 錄影狀態 | `GET /?custom=1&cmd=2016` | 無 | `<Value>` >0 = 錄影中 | 否 | `C0700d.java:863-873` | 靜態分析確認(有程式出處) |
| 全部設定的目前值 | `GET /?custom=1&cmd=3014` | 無 | 一串 `<Cmd>X</Cmd><Status>v</Status>` 成對出現;空值當 "0";3009==1 → TV 模式 2 | 否 | `C0700d.java:876-884, 727-757` | 靜態分析確認(有程式出處) |
| 通用寫設定 | `GET /?custom=1&cmd=<item.cmd>&par=<idx|1|0>` | 見上方「設定值的語意」;1002/2002 寫完會重啟串流 | Status 0 | 是 | `C0700d.java:1046-1049, 181-192`;`CamSettingsActivity.java:89-95, 212-226` | 靜態分析確認(有程式出處) |
| 快速改解析度 | `GET /?custom=1&cmd=<1002|2002>&par=<idx>` | 模式 0/4 → 1002;模式 1 → 2002 | Status 0 | 是 | `C0700d.java:1164-1174`;`AbstractC2923j.java:531-547` | 靜態分析確認(有程式出處) |
| 格式化 | `GET /?custom=1&cmd=3010&par=1` | 有確認對話框;兩個 UI 入口 | Status 0 | 是 | `C0700d.java:1219-1222`;`VF:com/lzx/camera/ViewOnClickListenerC1285b.java:130-135` | 靜態分析確認(有程式出處) |
| 回復預設 | `GET /?custom=1&cmd=3011&par=1` | 有確認對話框 | Status 0 → 事件 18,關閉控制畫面 | 是 | `C0700d.java:972-976, 1090-1092` | 靜態分析確認(有程式出處) |
| 改 WiFi | `cmd=3003&str=<ssid>` → `cmd=3004&str=<pwd>` → `cmd=3021` | 只有回應為 null 才中止;3003/3004 的 Status 不檢查 | 看 3021 的 Status | 是 | `C0700d.java:232-248, 1011-1014` | 靜態分析確認(有程式出處);3021 的語意是一般知識 |
| 校日期 | `GET /?custom=1&cmd=3005&str=yyyy-MM-dd` | **每次連線都自動送** | 忽略 | 是 | `C0700d.java:1038-1042, 917` | 靜態分析確認(有程式出處) |
| 校時間 | `GET /?custom=1&cmd=3006&str=HH:mm:ss` | 同上 | 忽略 | 是 | `C0700d.java:1041` | 靜態分析確認(有程式出處) |
| 剩餘空間 | `GET /?custom=1&cmd=3017` | 建構時、連線結束時、每次按快門後都會送 | `<Value>` bytes | 否 | `C0700d.java:594, 918, 952-956, 297-303` | 靜態分析確認(有程式出處) |
| 電量(每 15 s) | `GET /?custom=1&cmd=3019` | 預覽畫面才送 | `<Value>` int | 否 | `C0700d.java:984-988, 534-540` | 靜態分析確認(有程式出處) |
| 列檔 | `GET /?custom=1&cmd=3015` | 一次回全部 | `<File><NAME/><FPATH/><SIZE/><TIME/>…`(ATTR、TIMECODE 不讀);enum 為 ALL 時只回照片清單 | 否 | `C0700d.java:1237-1241, 599-648` | 靜態分析確認(有程式出處) |
| 下載 | `GET http://192.168.1.254` + FPATH(去掉 `A:`,`\` 換成 `/`) | 沒有 Range | 檔案內容,必須回 200 | 否 | `C0700d.java:629-630`;`C1503e.java:221-237`;`RunnableC1386c.java:71-244` | 靜態分析確認(有程式出處) |
| 縮圖 | `<檔案 URL>?custom=1&cmd=4001` | 照片和影片都會加 | 影像(格式不檢查) | 否 | `MediaModel.java:196-207`;`VF:p049f5/C1499a.java:73-85` | 靜態分析確認(有程式出處) |
| 刪檔 | `GET /?custom=1&cmd=4003&str=A:\<path>` | 有 async(1194)和 sync(1204)兩版 | Status 0 | 是 | `C0700d.java:1188-1209` | 靜態分析確認(有程式出處) |
| 重啟串流 | `GET /?custom=1&cmd=2015&par=1` | 播放器出錯或停止時、快速設定改解析度後、連線時的 3001 會送。從預覽畫面切模式時**不送**。韌體字串以 `935K` 開頭時全部不送 | 任何回應都重播 | 是 | `C0700d.java:1017-1024, 799-806, 144-148`;`AbstractC2923j.java:231-255` | 有疑點(`m14500J()` 的意思兩位驗證員說法不同:B 說是「控制畫面在前景」,C 說是錄影旗標 `f12831j`) |
| 切換 live 畫面 | `GET /?custom=1&cmd=3028&par=<0..3>` | 左右滑動循環 0..3,預設 2(`VF:com/lzx/camera/widget/player/SStreamPlayer.java:179, 429, 271-282`);兩條 live 連結相同時才啟用 | 刷新畫面 | 是 | `C0700d.java:1001-1008`;`SStreamPlayer.java:271-292`(`CamControlActivity.java:329-334` 只是 callback) | 有疑點(畫面對應見第 4 節「前後鏡頭」;「1 = 前鏡頭」是推測) |
| 廠商指令 8006 | `GET /?custom=1&cmd=8006` | 離開設定畫面時送;`&par=4` 版本只在從未被啟動的 SJ8Pro Activity | 忽略 | 不明(先當寫入) | `C0700d.java:1211-1216, 1058-1062`;`CamSettingsActivity.java:322-331` | 有疑點 |
| 推播:狀態 | TCP 3333 收到 `<Cmd>3020</Cmd><Status>n</Status>` | 程式只處理 1/2(錄影縮時開/關)、8/9(錄影開始/停止)、10/11(照片縮時開/關) | 刷新 UI | 否 | `C0700d.java:1097-1153`;`LZXCAM:11-56` | 靜態分析確認(有程式出處) |
| 推播:錄影秒數 | TCP 3333 收到 `<Cmd>8008</Cmd><Status>秒</Status>` | 超過 1 小時顯示有 bug(分鐘欄位歸 0) | 顯示 HH:MM:SS | 否 | `C0700d.java:1115-1119`;`C1657f.java:33-57` | 靜態分析確認(有程式出處) |
| Heartbeat | `GET /?custom=1&cmd=3016` | — | Status 0 | 否 | 無(grep 不到) | 僅一般知識(程式裡沒看到)(VD Cam 有用,見 3.D) |
| 未使用:目錄列表 | `GET /DCIM/{type}/` | 有宣告,沒有呼叫者 | 字串 | 否 | `LYCameraApi.java:13-14` | 有疑點(dead code) |

**檔案結構**:程式沒有寫死任何資料夾名稱,一律用 3015 回來的 FPATH。分類規則:
- .mp4/.mov/.ts 算影片。
- 影片 URL 轉小寫後含 `ro` → Emergency(鎖檔)。**這個比對很鬆**,路徑裡有 `FRONT`/`Front` 也會被判成鎖檔(有疑點,對雙鏡頭特別要注意)。
- 其他影片 → VIDEO;非影片 → PHOTO。
- 依 TIME 字串排序,新的在前(`C0700d.java:614-648`)。

手機端存到 `DCIM/LZX/<小寫檔名>`,.mov 改成 .mp4(`VF:p065h5/C1655d.java:53-59`)。

**串流**:預設 `rtsp://192.168.1.254:554/xxx.mp4` 和 `http://192.168.1.254:8192`(`C0701e.java:24-27`),連線時會被 2019 的回應覆蓋。播放用 libVLC,參數 `:network-caching=600`(`VF:com/lzx/camera/widget/player/SStreamPlayer.java:348-371`)。

### 3.C VF Cam type 3(192.168.100.1)

沒有實作:偵測得到(`VF:p191y4/AbstractC2923j.java:133-135`),但 factory 什麼都不建,App 只顯示「Oh...」。兩個 App 的其他地方都找不到 `192.168.100`。

### 3.D VD Cam 1.17 chip 5:Novatek 式(192.168.1.254)

**連線方式**

- **HTTP**:OkHttp wrapper `VD:p243x7/C2338j`,純 GET。`str` **沒有 URL encode**,直接字串串接(`VD:p019b8/C0414h.java:823-829, 871-877`)。`par` 跟 `str` 同時有值時優先用 `par`。逾時:`f8571t` 設 30 s(`C2338j.java:62`),照 OkHttp 欄位順序應該是 read timeout(一般知識)。
- **回應**:body 必須以 `<?xml` 開頭,`<Status>` 是負數代表錯誤(`VD:p011b/C0363d.java:1334-1347`)。標籤取值用 `C0414h.a.m1554a`(`C0414h.java:62-65`)。
- **沒有 TCP 3333 推播**,也沒有 token。
- **Heartbeat**:live 期間每 10 s 送一次 3016(`VD:p182r6/C1814m.java:66-88`;`C0407a.java:5680-5682`;`C0414h.java:535-567`)。
- **連線順序**(`C0407a.java:1718-1970`,驗證員整理):
  1. 先另外取 3012(結果餵給 connection)
  2. 3037 → 8005 → 3005/3006 → [ENCAP 時送 3001 par=1] → 3024 → 2019 → [3001 par=0] → [3001 par=1] → 2016 → [>0 時送 2009] → 3014 → **3005/3006 再送一次** → getResolution → 3024 再送一次
  
  連線過程本身就有寫入(校時、切模式)。

**指令表**

| 用途 | 請求 | 參數 | 回應 | 寫入? | 出處 | 狀態 |
|---|---|---|---|---|---|---|
| 握手:查工作模式(方法名 `getWorkMode`,`C0414h.java:266`) | `GET /?custom=1&cmd=3037` | 無 | `<Value>` 0/1/2 → 1;4 → 0;其他照原值;缺值或失敗 → -1(中止連線) | 否 | `VD:p019b8/C0414h.java:444-491`;`C0407a.java:1724-1732` | 靜態分析確認(有程式出處) |
| 韌體指紋 | `GET /?custom=1&cmd=8005` | 無 | `<String>` 必須 startsWith `*LZXA221_935H_V1.05-WZX_456#_MODIFY*` | 否 | `C0407a.java:1734-1750, 2178-2194`;`VD:p212u7/C2045h.java:61-65` | 靜態分析確認(有程式出處) |
| 校日期(方法名 `setDate`,`C0414h.java:332`) | `GET /?custom=1&cmd=3005&str=yyyy-MM-dd` | 連線時送兩次 | Status | 是 | `C0414h.java:571-627`;`C0407a.java:1751-1760, 1913-1926` | 靜態分析確認(有程式出處) |
| 校時間 | `GET /?custom=1&cmd=3006&str=HH:mm:ss` | 3005 Status ≥0 才送 | Status | 是 | `C0414h.java:612-626` | 靜態分析確認(有程式出處) |
| 切模式(方法名 `setWorkMode`,`C0407a.java:553`) | `GET /?custom=1&cmd=3001&par=N` | App 模式 1 → `"1"`,5 → `"0"`;222 → `par=2`(失敗時等 500 ms 回報失敗,**不重試**);223 → 恢復前一個模式;112 → 不送;表外的模式送 `par=`(空值) | Status | 是 | `C0407a.java:717-842, 5476-5480`;`VD:p243x7/AbstractC2326a.java:66-83` | 靜態分析確認(有程式出處);movie/photo/playback 這些名稱是一般知識 |
| 錄影開 / 關(方法名 `record`,`C0407a.java:454`) | `GET /?custom=1&cmd=2001&par=<1|0>` | 改設定或格式化前,2016>0 就先送 par=0 | Status;-12/-13 → UI 錯誤 2;成功後讀 2009 | 是 | `C0414h.java:529-531`;`C0407a.java:5575-5627, 4840-4847` | 靜態分析確認(有程式出處) |
| 拍照(方法名 `capture`,`C0407a.java:78`) | `GET /?custom=1&cmd=1001&par=<0|1>` | ForceRtsp==1 時:切到 5 → 等 100 ms → 1001 → 等 100 ms → 切回 1 | Status | 是 | `C0407a.java:1129-1240, 5002-5003`;1001 另見 `:1292, :1377` | 有疑點(par 的意思不明,jadx 型別推論失敗) |
| 拍照(方法名 `snap`,`C0407a.java:581`) | `GET /?custom=1&cmd=2017` | 送完等 500 ms;「錄影中才能用」是推測,程式沒確認 | Status | 是 | `C0407a.java:844-890` | 靜態分析確認(指令與等待有程式出處);用途名稱是 Kotlin 方法名 |
| 切鏡頭 / PiP | `GET /?custom=1&cmd=3028&par=N` | App 1→0、2→1、3→2、4→3,其他→0;讀回來時 0→1、1→2、2→3、3→4,其他→3(`VD:p019b8/C0407a.java:681-691`)。方法名 `switchCamera`(`C0407a.java:606`) | Status | 是 | `C0407a.java:679-707, 894-930` | 有疑點(畫面對應見第 4 節「前後鏡頭」;「1 = 前鏡頭」是推測) |
| Live 連結 | `GET /?custom=1&cmd=2019` | 無 | Movie/Photo 連結;錄影模式或 ForceRtsp==1 用 RTSP;播放用 IjkMediaPlayer | 否 | `C0414h.java:1295-1333`;`C0407a.java:5037-5042` | 有疑點(`ly_preferences.json:16-21` 把 2019 標成間隔錄影) |
| 裝置 / 韌體設定 | `GET /?custom=1&cmd=3012` | 無 | `<ProModel>` 0/1(其他值 → 不支援);`<Version>`;`<ForceRtsp>`;`ENMOV=1` → 1、`ENCAP=1` → 2(ENCAP 優先);`<ProNo>=="6700"` | 否 | `C0414h.java:1337-1370`;`C0407a.java:4929-5026` | 靜態分析確認(有程式出處) |
| 讀 WiFi SSID / 密碼 | `GET /?custom=1&cmd=3029` | 3012 成功後才送 | `<SSID>`、`<PASSPHRASE>`(**回應含密碼**) | 否 | `C0414h.java:1374-1407`;`C0407a.java:5013-5026` | 靜態分析確認(有程式出處) |
| 改 SSID(方法名 `setWifiSSID`,`C0414h.java:385`) | `cmd=3003&str=<ssid>` → `3021` → `3018` | 長度 >32 在本機就擋;UI 限 3..22 | Status | 是 | `C0414h.java:714-794`;`VDres:res/raw/ly_preferences.json:200-208` | 靜態分析確認(有程式出處) |
| 改密碼(方法名 `setWifiPassword`,`C0414h.java:360`) | `cmd=3004&str=<pwd>` → `3021` → `3018` | 長度 >26 擋;UI 限 8..16 | Status | 是 | `C0414h.java:628-712` | 靜態分析確認(有程式出處) |
| 3021 / 3018 | `GET /?custom=1&cmd=3021`、`cmd=3018` | 改 WiFi 後的套用步驟 | 照字面讀:同一段邏輯在 `C0414h.java` 出現 4 次(密碼 `:653-662, 694-703`、SSID `:743-746, 785-788`),「3021 成功時回 -1,只有失敗才送 3018」;語意不明 | 是 | `C0414h.java:653-662, 694-703, 743-746, 785-788` | 有疑點(語意不明) |
| Heartbeat(方法名 `sendHeartMsg`,`C0414h.java:310`) | `GET /?custom=1&cmd=3016` | 每 10 s | Status ≥0 = 存活 | 否 | `C0414h.java:535-567`;`C1814m.java:66-88` | 靜態分析確認(有程式出處) |
| 全部設定的目前值 | `GET /?custom=1&cmd=3014` | 無 | Cmd/Status 成對;`map["2016"]=="1"` = 錄影中;2003 = 循環錄影;3028 = 鏡頭;2007 = 錄音 | 否 | `C0414h.java:1011-1078, 496-526` | 靜態分析確認(有程式出處) |
| 選單 | `GET /?custom=1&cmd=3031&str=all` | — | `<Item><Cmd/><Name/><MenuList><Option><Index/><Id/></Option>…` | 否 | `C0414h.java:1247-1254`;`VD:p011b/C0364e.java:689-719` | 靜態分析確認(有程式出處) |
| 解析度清單 | `GET /?custom=1&cmd=3030` | z9 恆為 false,實際上不會送 | `<Item><Size/><FrameRate/><Index/><Name/>` | 否 | `C0414h.java:1251-1290` | 有疑點(dead path) |
| 錄影秒數(方法名 `getRecordTime`,`C0414h.java:200`;是否錄影中 `isRecording`,`:288`) | `GET /?custom=1&cmd=2016` | 無 | `<Value>`,失敗回 0 | 否 | `C0414h.java:1080-1114` | 靜態分析確認(有程式出處) |
| 最長 / 剩餘錄影時間(方法名 `getMaxRecordTime`,`C0414h.java:131`) | `GET /?custom=1&cmd=2009` | 無 | `<Value>` | 否 | `C0414h.java:936-970` | 靜態分析確認(有程式出處) |
| SD 狀態(方法名 `getSdcardStatus`,`C0414h.java:244`) | `GET /?custom=1&cmd=3024` | 無 | `<Value>`;反編譯碼字面上是 `f2522f = (v != 1)`,17/33 那兩項是多餘的 | 否 | `C0414h.java:1156-1190`;`C0407a.java:1781-1792` | 有疑點 |
| 剩餘空間 | `GET /?custom=1&cmd=3017` | 無 | `<Value>` long | 否 | `C0414h.java:1118-1152` | 靜態分析確認(有程式出處) |
| 電量(方法名 `getBatteryInfo`,`C0414h.java:109`) | `GET /?custom=1&cmd=3019` | 無 | 0→4、1→3、2→2、3→1、4→0,其他→5(推測是充電中) | 否 | `C0414h.java:898-932`;`C0407a.java:4904-4918` | 靜態分析確認(有程式出處) |
| 列檔 | `GET /?custom=1&cmd=3015` | 不分頁(page>0 回空);呼叫 222 的地方沒追到 | `<File><name/><fpath/><size/><time>yyyy/MM/dd hh:mm:ss</time><attr/>`;`attr=="33"` → 鎖檔,檔名前加 `EMR_`;新的在前;只要有一筆解析失敗,整份清單變空 | 否 | `C0407a.java:5058-5196`;`VD:p019b8/C0410d.java:42-157`;`VD:p043d7/C0829b.java:14-19` | 靜態分析確認(有程式出處) |
| 下載 | `GET http://192.168.1.254` + fpath(去掉 `A:`,`\` 換成 `/`) | URL 組法確認 | — | 否 | `C0410d.java:101, 115-117` | 靜態分析確認(下載程式存在):`VD:p252y7/C2396j.java:44-56` 用 OkHttp 對完整 URL 做純 GET,沒有 header、沒有 Range;`:92` 回應不成功即失敗;`:107` 2 MB buffer;`:108` 存檔名一律 `.concat(".mp4")`,所以本機副檔名不代表原始 TS 格式。呼叫端:`VD:p134m6/C1405d.java:98, 330`、`VD:p252y7/ProgressDialogC2393g.java:67`、`VD:p252y7/C2387a.java:30-39`。傳入的檔名是否本身已含副檔名沒有追 |
| 縮圖 | `<檔案 URL>?custom=1&cmd=4001` | — | JPEG | 否 | `C0410d.java:122-124` | 靜態分析確認(有程式出處) |
| 刪檔(方法名 `deleteMediaFile`,`C0407a.java:164`) | `GET /?custom=1&cmd=4003&str=A:\<path>` | 反斜線不編碼;多選刪除時逐檔同步送 | Status | 是 | `C0407a.java:4704-4734, 212-232` | 靜態分析確認(有程式出處) |
| 格式化(方法名 `formatSDCard`,`C0407a.java:283`) | `GET /?custom=1&cmd=3010&par=1` | 錄影中先停錄影 | Status | 是 | `C0407a.java:4788-4870` | 靜態分析確認(有程式出處) |
| 回復預設(方法名 `reset`,`C0407a.java:491`) | `GET /?custom=1&cmd=3011&par=1` | — | Status | 是 | `C0407a.java:5638-5678` | 靜態分析確認(有程式出處) |
| 通用寫設定 | `GET /?custom=1&cmd=<cmd>&par=<v>` | 錄影中先停錄影;選項值見第 7 節 Q4 | Status | 是 | `C0407a.java:5715-6641`(`C0414h.m1532o` 呼叫在 `:5906, 5956, 6146, 6196, 6373, 6423, 6591, 6641`);改最長循環錄影時間的方法名 `updateMaxLoopRecordTime`(`:628`) | 靜態分析確認(有程式出處) |
| 字串設定 9957 | `GET /?custom=1&cmd=9957&str=<value>` | ly_preferences 裡沒有對應 UI | Status | 是 | `C0407a.java:5898-5906` | 有疑點(用途不明) |
| 錄音(方法名 `enableAudio`,`C0407a.java:236`) | `cmd=2007&par=<0|1>` | — | Status | 是 | `C0407a.java:4747-4786` | 靜態分析確認(有程式出處) |
| 其他選單項目 | 2002、2003、2004、2005、2006、2008、2011、2012、2019、1002、1007、1012、3007–3009、9001–9015 | 選項由裝置 3031 提供;9015 是 `pref_play_sound`(備註寫語種選擇) | Status | 是 | `VDres:res/raw/ly_preferences.json:4-199` | 靜態分析確認(有程式出處) |
| 鎖檔 / 保護 | 無 | 這個後端沒有任何保護指令,鎖檔狀態只能讀(attr 33) | — | — | `C0410d.java:60` | 僅一般知識(程式裡沒看到)(Novatek 有時有,這裡沒有) |

**VD 保留的 Kotlin 方法名**:VD 的 jadx 輸出在協程 metadata(`@InterfaceC1156e`)裡保留了原始 Kotlin 類別與方法名,類別是 `<廠商套件>.LyCase`(`LyCase.kt`,對應 `C0407a`)和 `<廠商套件>.LyProtocol`(`LyProtocol.kt`,對應 `C0414h`)。這些名稱只是方法名,不等於已確認的指令語意。

| 類別 | 方法名(`VD:p019b8/` 檔內行號) |
|---|---|
| `LyCase`(`C0407a.java`) | `capture` :78(1001)、`snap` :581(2017)、`switchCamera` :606(3028)、`formatSDCard` :283、`deleteMediaFile` :164、`reset` :491、`record` :454、`setWorkMode` :553、`updateMaxLoopRecordTime` :628、`enableAudio` :236 |
| `LyProtocol`(`C0414h.java`) | `getWorkMode` :266、`sendHeartMsg` :310、`setDate` :332、`getSdcardStatus` :244、`getMaxRecordTime` :131、`getRecordTime` :200、`isRecording` :288、`getBatteryInfo` :109、`setWifiSSID` :385、`setWifiPassword` :360 |

**與 VF Cam 的差異**:沒有 3333 推播;heartbeat 用 3016;多了 3037、3029、2017、2009、3018、9957;`str` 不編碼;鎖檔用 `attr==33` 判斷,不靠路徑含「ro」。

### 3.E VD Cam 其他路徑

| 用途 | 請求 | 參數 | 回應 | 寫入? | 出處 | 狀態 |
|---|---|---|---|---|---|---|
| 選後端 | 不送請求;讀 DHCP server / gateway | 1.254 → 5;其他 → 1(stub) | int | 否 | `VD:<廠商套件路徑>/.java:41-46, 87-183`;`VD:p077g8/C1092a.java:26-58`;`VD:com/rxt/app/MainActivity.java:184` | 靜態分析確認(有程式出處) |
| Stub(chip 1) | 不送請求 | — | 所有方法回 false / 0 / "" / 空集合 | 否 | `VD:p243x7/C2333e.java:12-142` | 靜態分析確認(有程式出處) |
| 除錯播放 | `GET http://192.168.1.1/mnt/mmc/Normal/ch0/REC20210302-093143-281.ts` | 寫死;沒有任何地方啟動這個 Activity | MPEG-TS | 否 | `VD:p105j6/ViewOnClickListenerC1249b.java:59-64`;`VD:com/rxt/app/VideoPlayTestActivity2.java:73-81`;`VDres:AndroidManifest.xml:47-49` | 靜態分析確認(有程式出處)(dead code) |
| 假設:`/mnt/mmc` 同層資料夾(Emr、ch1 等)和目錄列表 | 例如 `GET http://192.168.1.1/mnt/mmc/Normal/ch1/` | — | 不明 | 否 | — | 僅一般知識(程式裡沒看到) |

---

## 4. 跨後端整理:行車記錄器相關設定

| 功能 | Novatek 式(VF type 2 / VD chip 5) | Ambarella(VF type 1) | 狀態 |
|---|---|---|---|
| **循環錄影** | `cmd=2003&par=<idx>`。VF en/ja 範本的預設標籤是 `[Off, 3 Mins, 5 Mins, 10 Mins]`(`VFres:assets/caparams/LZXCAM:864-870`),但**裝置 3031 有回就整個換掉**,所以 idx 的意思由裝置的清單順序決定。`VDres:res/raw/ly_preferences.json:11-13`(strRes `pref_loop_recording`)、`VDres:res/values/strings.xml:209`(「Cyclic Record」)。VD 會把 Id 解析成 `<n>min` → n×60 s、`<n>sec` → n s(`VD:p019b8/C0407a.java:1086-1104`)。目前值:3014 `map["2003"]` | 沒有 key(要靠缺少的 caparams) | 靜態分析確認(有程式出處);實際選項值要看 3031 |
| **G-sensor 靈敏度** | `cmd=2011&par=<idx>`,範本沒有預設清單,標籤全部來自 3031(`LZXCAM:349-350`;`VDres:res/raw/ly_preferences.json:171-173`,note「重力感应」、strRes `pref_g_sensor`;`VDres:res/values/strings.xml:201`)。翻譯表 `assets/cam_preferences_tran` 有 off/low/med/high 這些 key,推測選項是 OFF/LOW/MED/HIGH | 沒有 | 指令:靜態分析確認(有程式出處);選項值:有疑點 |
| **錄影格式 TS / MP4** | **沒有任何指令或設定**。只有解析度 `cmd=2002`。兩個 App 在列檔時都把 .ts/.mp4/.mov 當影片 | 沒有 | 僅一般知識(程式裡沒看到):如果 RX5 有這個選項,只會出現在它的 3031 回應裡 |
| **停車監控** | 沒有專用指令。最接近的是移動偵測 `cmd=2006&par=<0|1>`(`LZXCAM:340, 1120-1125`;`ly_preferences.json:164-169`),把它叫成「停車」是我們的詮釋 | 沒有 | 有疑點 |
| **開機自動錄影** | `cmd=2012&par=<0|1>` | 沒有 | 靜態分析確認(有程式出處) |
| **鎖檔 / 事件資料夾** | 讀取:VF 看 FPATH 小寫含 `ro`(很鬆,會誤判 `front`)(`VF:p023c5/C0700d.java:617-618`);VD 看 `attr=="33"`,檔名前加 `EMR_`(`VD:p019b8/C0410d.java:60, 113-132`)。**沒有鎖檔或解鎖的寫入指令**。Novatek 的 2017 在 VF 是 grep 不到;在 VD 的方法名是 `snap`(拍照,「錄影中」是推測),不是鎖檔 | 沒有 | 讀取:靜態分析確認(有程式出處);鎖檔指令:僅一般知識(程式裡沒看到) |
| **前後鏡頭** | 只有 live 畫面切換 3028(0..3)。VF 的 `SStreamPlayer` 每次滑動換一張 `mipmap/image_0..3`(`SStreamPlayer.java:284-292`),圖上寫著「1」「2」:0 = 只有畫面 1;1 = 只有畫面 2;2 = 1 為主畫面、2 為子母(PiP);3 = 2 為主畫面、1 為 PiP。預設 2(`:179, 429`),滑動循環 0..3(`:271-282`)。輔助:`VDres:assets/helper_en/helper_en.html:518`(front / back 畫面切換說明)。「畫面 1 = 前鏡頭」是推測,沒有程式或資源明寫。VD 讀回對應 0→1、1→2、2→3、3→4,其他→3(`VD:p019b8/C0407a.java:681-691`)。列檔不分前後,後鏡頭的檔案就是清單裡多出來的項目;資料夾名稱和 A/B 後綴都是一般知識 | 沒有 | 3028:有疑點(值的畫面對應有圖證,前 / 後對應是推測) |

> **搜尋範圍說明**:TS/MP4 錄影格式切換、停車監控、鎖檔 / 保護指令,在兩個 App 都搜過、都沒找到。設定資源裡只有格式化 `format=3010`(`VDres:res/raw/ly_preferences.json:219-222`、`LZXCAM:1192`);`VD:p243x7/AbstractC2326a.java:36-173` 的抽象方法沒有任何鎖檔 / 保護方法;UI 說明(`VDres:assets/helper_en/helper_en.html`)只提到可以瀏覽「emergency video files」。

---

## 5. 寫入類指令總表(Phase 2 前必須先問使用者)

> **下面每一項在 Phase 2 送出之前都要先問使用者,得到同意才送。** 另外要特別注意:兩個 App 的**連線流程本身就會寫入**(3005/3006 校時、3001 切模式),probe 不能照抄 App 的連線順序。

| 類別 | Novatek 式 | Ambarella |
|---|---|---|
| 刪檔 | `4003&str=A:\…` | `1281` |
| 格式化 | `3010&par=1` | `4` |
| 回復原廠設定 | `3011&par=1` | `2 default_setting on` |
| 改設定 | `<cmd>&par=`(2002/2003/2004/2005/2006/2007/2008/2011/2012/2019/1002/1007/1012/3007–3009/9001–9015)、`9957&str=`(VD) | `260` → `2` → `259` |
| 錄影開 / 關、拍照 | `2001`、`1001`、`2017`(VD) | `513`、`514`、`769` |
| 切模式 | `3001`(par=2 是 playback,VF 開媒體列表時會送) | `2 camera_mode`、`2051`/`2052` |
| 串流 / 畫面 | `2015&par=1`、`3028&par=` | `259`、`260` |
| 時間設定 | `3005&str=`、`3006&str=` | 沒有 |
| WiFi 改名 / 改密碼 | `3003`、`3004`、`3021`、`3018`(VD) | 沒有 |
| 韌體更新 | **兩個 App 都沒有** | 沒有 |
| 關機 / 不明 | `8006` | `12 cam_off` |
| 敏感讀取(唯讀但回應含密碼) | `3029` 會回 `<PASSPHRASE>`。可以送,但結果不寫進 log 或 repo | — |

---

## 6. Phase 2 驗證清單(建議依序打的唯讀指令;實際用的是 `tools/rx5_phone_probe.py`)

一般原則:
- 每個請求之間至少間隔 500 ms,timeout 10 s。
- 原始回應存到本機檔案,3029 的密碼要遮蔽。
- 有任何一步回錯誤就停下來回報,不自動重試寫入類的東西。

### 6.0 共同步驟(還不碰相機的 API)

1. 讀手機或電腦目前的 gateway / DHCP server IP。
2. 只對該 IP 的 TCP 80、554、3333、8192、7878、8787 做 connect 測試(連上就關)。
3. 依 IP 和開著的 port 決定走 6.1、6.2 或 6.3。

### 6.1 192.168.1.254(Novatek 式)

| 順序 | 請求 | 目的 |
|---|---|---|
| 1 | `GET /?custom=1&cmd=3016` | heartbeat(VD 有用),確認 API 活著 |
| 2 | `GET /?custom=1&cmd=3012` | 韌體字串、ProNo、ENCAP、ProModel、ForceRtsp |
| 3 | `GET /?custom=1&cmd=8005` | 指紋是否為 `LZXA221_935H…` |
| 4 | `GET /?custom=1&cmd=3037` | 目前工作模式 |
| 5 | `GET /?custom=1&cmd=3031&str=all` | **最重要**:完整選單。確認有沒有 2003、2011、2006、停車或格式類項目;看 `<Index>` 和清單位置是否一致 |
| 6 | `GET /?custom=1&cmd=3014` | 全部目前值 |
| 7 | `GET /?custom=1&cmd=3024` | SD 狀態 |
| 8 | `GET /?custom=1&cmd=2016` | 是否錄影中 |
| 9 | `GET /?custom=1&cmd=2009` | 錄影時間 |
| 10 | `GET /?custom=1&cmd=3017` | 剩餘空間 |
| 11 | `GET /?custom=1&cmd=3019` | 電量 |
| 12 | `GET /?custom=1&cmd=2019` | live 連結(確認 2019 的意思) |
| 13 | 被動開 TCP 3333 讀 30 秒(只收不送) | 看有沒有 3020/8008 推播 |
| 14 | `GET /?custom=1&cmd=3015` | 列檔。**不先送 3001&par=2**;如果回空清單或錯誤,停下來問使用者能不能切 playback |
| 15 | 挑一個 3015 的檔案,`GET <URL>?custom=1&cmd=4001` | 縮圖 |
| 16 | 挑一個小檔案,`GET <URL>`,只讀前 1 MB 就關 | 確認下載路徑、Content-Length、TS 格式(0x47 sync byte) |
| 17(選擇性,要先問) | `GET /?custom=1&cmd=3029` | 讀 WiFi 設定,回應含密碼 |
| 18(選擇性) | 用 ffprobe 開 2019 拿到的 RTSP / MJPEG URL 幾秒 | 確認串流 |

### 6.2 192.168.42.1(Ambarella)

| 順序 | 請求 | 目的 |
|---|---|---|
| 1 | TCP 7878:`{"msg_id":257,"token":0}` | 取 token(session 狀態,不寫入儲存) |
| 2 | `{"msg_id":11,"token":N}` | 裝置資訊 / chip |
| 3 | `{"msg_id":3,"token":N}` | 全部設定 |
| 4 | `{"msg_id":1,"type":"camera_mode","token":N}` | 模式 |
| 5 | `{"msg_id":515,"token":N}` | 錄影時間 |
| 6 | `{"msg_id":13,"token":N}` | 電量 |
| 7 | 被動收 msg 7 通知 30 秒 | — |
| 8 | `GET http://192.168.42.1/DCIM/100MEDIA/`、`/SD/AMBA/` | 列檔 |
| 9(要先問) | `{"msg_id":258,"token":N}` 結束 session | 這個 App 沒有用,僅一般知識 |

### 6.3 192.168.1.1 或其他 IP

| 順序 | 請求 | 目的 |
|---|---|---|
| 1 | `GET http://192.168.1.1/` | 看首頁或 server header |
| 2 | `GET http://192.168.1.1/mnt/mmc/` | 試目錄列表(僅一般知識) |
| 3 | 如果有列表:`Normal/`、`ch0/`、`ch1/`、事件資料夾 | — |
| 4 | 沒有結果就停下來,改成抓 VF Cam+ 本身的封包或 APK | 這兩個 App 沒有這種韌體的控制協定 |

---

## 7. 未解問題

1. **RX5 的 gateway IP 是哪一個?** 決定一切。100.1 或 1.1 的話,這兩個 App 都沒有實作,要直接拆 VF Cam+。
2. **RX5 能通過 8005 指紋和 3031 前三項的檢查嗎?** 不能的話,VF Cam+ 一定有我們沒看到的分支。
3. **VF Cam+ 本身還沒拆。** 它可能有額外的後端、caparams 或白名單。
4. **選項值的編碼**:VF 送的 par 是 3031 `<Id>` 清單的位置;VD 的通用寫入用 `<Index>`,但循環錄影的輔助函式又用位置查。兩者不一致時,要以實機 3031 原始 XML 為準。
5. **2019** 是「live 連結」還是「間隔錄影」設定?程式碼和資源檔互相矛盾。
6. **3028 的 0..3**:畫面形狀已由 `SStreamPlayer` 的圖確認(見第 4 節「前後鏡頭」),未解的是「畫面 1 / 2」誰是前鏡頭、誰是後鏡頭(推測 1 = 前)。
7. **8006、3021、3018、9957** 的語意不明。
8. **TS/MP4 格式、停車監控、鎖檔指令**:程式和資源裡都沒有。只能看 RX5 的 3031,或者它根本不支援。
9. **鎖檔資料夾和前後鏡頭的實際命名**:VF 的 `ro` 比對可能把 `Front` 誤判成鎖檔。
10. VF 2015 跳過條件裡的 `m14500J()` 到底是「控制畫面在前景」還是「錄影中」?兩位驗證員說法不同。
11. VD 的下載程式碼已找到(`VD:p252y7/C2396j.java:44-56`:OkHttp 純 GET、無 Range、存檔名一律加 `.mp4`,見 3.D 下載列);未追的是傳入的檔名是否已含副檔名。
12. VD 3024 的 SD 狀態判斷,反編譯結果有問題。
13. TS 內嵌的 GPS 在 VD 需要向 `gps.goodcam.net` 取 key(只影響 GPS 疊圖,不影響傳檔)。

---

## 8. 附錄:被驗證員推翻或更正的說法

| 原說法(出自哪份分析) | 驗證結果 |
|---|---|
| 任務前提:「LY 後端是 type 3(192.168.100.1)」(C) | **推翻**。LY 後端就是 type 2 / 192.168.1.254,type 3 沒有實作(`VF:p191y4/C2921h.java:33-36`) |
| Ambarella 1285 失敗時「只重送 1285」(A) | **推翻**。會重送整組 261 + 1285(`VF:p033d5/C1385b.java:293-298, 242-244`) |
| Ambarella 8787「讀到 socket 關閉為止」(A) | **推翻**。是讀到 `get_file_complete` 把旗標清掉並關 socket;碰到 EOF 會丟例外(`C1385b.java:123`;`C1388e.java:462-465`) |
| Ambarella「index 2 在 SJ8PRO 改送 2051,其他型號照常送 camera_mode」(A) | **更正**。index 2 在任何型號都不送 camera_mode;SJ8PRO 在 playback 中只送 2052(`C2862e.java:1129-1146`) |
| Ambarella 引用 `C1503e.java:205-208`(Emergency 分支)(A) | **更正**。實際在 `:214`;選下載方式的程式在 `:221-238` |
| VF「選單項目只有 3031 列出才會出現」(B) | **推翻**。en/ja 範本有預設清單的 2003、2006,以及 3004/3010/3011/3017/3012 都會保留 |
| VF「切模式後送 2015 重啟串流」(B/C) | **推翻**。從預覽畫面切模式時不送,只重開播放器 |
| VF 3001 會送 `par=4`(C) | **推翻**。可達的程式只送 0/1/2;4 只出現在挑 live 連結的分支 |
| VF 3012「有額外 `<String>` 行才強制型號 LZXCAM」(C)/「多於一個欄位」(F) | **推翻**。只要有一行以 `<String>` 開頭就成立(`VF:p023c5/C0698b.java:78-89`) |
| VF 8005 檢查「第一個」`<String>`(C) | **推翻**。檢查的是最後一個(`C0700d.java:693-696`) |
| VF 3014 引用 `AbstractC2923j.java:533-548`(C) | **推翻**。那段是快速設定選擇器;3009 旗標在 `C0700d.java:880` |
| VF 8006 `par=4` 在離開 App 時送出(C) | **推翻**。只出現在從未被啟動的 CamControlSJ8ProActivity |
| VF 下載出處 `VF:p041e5/C1427a.java:80`(C) | **推翻**。那是 Glide 載入預覽圖,不是下載 |
| VF 3031 只有 9001–9015 這種空列會被移除(C) | **更正**。任何 type ≠ -1 的空列都會被移除,開關類(2004/2006/2012)也一樣 |
| VF HTTP 模板「`custom=1&cmd=&par=` 是假設」(F) | **推翻**。模板就在程式碼裡(`LYCameraApi.java:16-26`) |
| VF「2019 在連線時從 3031 結果裡讀」(F) | **推翻**。2019 是單獨送出的指令,回的是 live 連結(`C0700d.java:848-851`) |
| VF「選項清單由 `m4256U0` 填入」(F) | **推翻**。`m4256U0` 只收集 Name 做檢查;填選項的是第二次 3031 的 `m4254S0` |
| VF「2003 的 idx 對應範本順序 Off/3/5/10」(F) | **推翻**。裝置 3031 會覆蓋,順序以裝置為準 |
| EV 出處「LZXCAM:2005 row」(F) | **推翻**。實際在 `LZXCAM:163-168` |
| 格式化確認文字出自 LZXCAM(F) | **更正**。出自 `VDres:res/values/strings.xml:222` |
| VF 3019「意思不明」(F 驗證員) | 與 B/C 衝突:B/C 有程式出處證明它是電量查詢(`C0700d.java:534-540`),以 B/C 為準 |
| VD 3037 的對應「反編譯碼很亂」(D) | **更正**。對應很明確:0/1/2→1、4→0、其他照原值、失敗→-1 |
| VD 3001 222「500 ms 後重試」(D) | **推翻**。不重試;另外表外模式會送空的 `par=` |
| VD 3012「ENMOV/ENCAP 共用一個旗標」(D) | **推翻**。ENMOV→1、ENCAP→2,ENCAP 優先 |
| VD 3024「1/17/33 視為有卡」(D) | **不成立**。反編譯碼字面上只判斷 `v != 1` |
| VD 3015「`hh` 會讓下午的時間全錯」(D) | **推翻**。SimpleDateFormat 預設 lenient,只有 12 點會變 00(一般知識) |
| VD 3015「依時間排序」(沒講方向)(D) | **更正**。新的在前;只要一筆解析失敗,整份清單變空 |
| VD 下載出處 `VD:p191s6/C1878e.java:122-132`(D) | **推翻**。那只是 UI model 對應;真正的下載程式在 `VD:p252y7/C2396j.java:44-56`(後來找到,見 3.D 下載列) |
| VD 9015 = 「voice language」(D) | **更正**。是 `pref_play_sound`(備註語種選擇);相機語言是 3008 |
| VD 3021 / 3018「套用 / 重連」(D) | 降為「有疑點」:照字面讀,同一邏輯在 `C0414h.java:653-662, 694-703, 743-746, 785-788` 出現 4 次(3021 成功回 -1,只有失敗才送 3018),語意不明 |
| VD 其他路徑「`/mnt/mmc` 有 Emr、ch1 同層資料夾」(E) | **無法驗證**。程式只有 `Normal/ch0` 一行,所以標為「僅一般知識」 |
| VD 原生函式庫「只有 ffmpeg/ijk/pdfium/x264」(E) | **更正**。還有 libconceal、libmp4Parser-lib、libffmpegkit、libmodft2、libmodpng,但都沒有協定字串 |
