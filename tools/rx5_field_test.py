"""RX5 一次跑完的現場測試(iPhone a-Shell 用)。

    python3 rx5_field_test.py            # 只跑唯讀測試
    python3 rx5_field_test.py --writes   # 唯讀 + 使用者 2026-11-15 核准的三個寫入測試

唯讀:全部狀態指令、目錄列表、縮圖、部分與完整下載、HEAD / Range(含檔尾)、同時兩路下載、正在錄的檔、MJPEG(含 fps / 解析度)、TCP 3333 全程背景聽、RTSP OPTIONS。
寫入(只有 --writes 才送,使用者已核准):
  W1 校時 3005/3006(設成手機目前時間)
  W2 3028 切即時畫面 0/1/3 各抓一張 MJPEG,再切回原值
  W3 3001 切 playback 再切回錄影;結束時確認恢復錄影,沒有就補送 2001 par=1
  W4 2003/2011/2006/2004/2008/2012 各寫一次目前值(設定不變),測韌體接不接受;讀回變了就立刻寫回原值
  W5 2011 / 2003 試 0..3 中原值以外的值,每次讀回,最後改回原值(最多重試 5 次)
不會送:3010 格式化、3011 回復預設、4003 刪檔、WiFi 修改、任何韌體指令。

執行順序:唯讀 → 串流 → 寫入(W1 → W4 → W5 → W2 → W3;W3 的恢復錄影最後跑,涵蓋前面所有寫入)→ 下載 → 最後確認錄影。
寫入前先確認 8005 指紋是 RX5、3014 讀得到 2001/2016/3028、3037 == 1,否則整段略過。
結果在 rx5_field_<時間戳>/(log 邊跑邊寫),最後打包成同名 .zip,AirDrop 回 Mac。結尾會印 RECORDING OK 或 NOT RECORDING。
"""

import os
import re
import socket
import sys
import threading
import time
import urllib.request
import zipfile

ALLOW_WRITES = "--writes" in sys.argv
ARGS = [a for a in sys.argv[1:] if not a.startswith("--")]
CANDIDATE_HOSTS = ["192.168.1.254", "192.168.42.1", "192.168.100.1", "192.168.1.1"]
PORTS = [80, 554, 3333, 8192, 21, 23, 8080, 7878, 8787]
TIMEOUT_S = 8
OUT_DIR = ""  # main() 設成 rx5_field_<時間戳>,不覆蓋舊結果
SLOW_TIMEOUT_S = 20  # 切模式、開始錄影這類指令可能比較慢
RECOVERY_BUDGET_S = 60
RX5_FINGERPRINT = "*LZXA221_935H_V1.05-WZX_456#_MODIFY*"
MIN_FREE_FOR_FULL = 1_500_000_000  # 兩個完整 TS 約 560 MB,再留 zip 和餘裕
SAMPLE_BYTES = 4 * 1024 * 1024
CONCURRENT_BYTES = 8 * 1024 * 1024
FULL_DOWNLOAD_BUDGET_S = 300  # 每個檔最多下載 5 分鐘,超過就停(記錄已下載量)
MJPEG_BYTES = 400 * 1024
MJPEG_MEASURE_S = 5
RECOVERY_CALL_TIMEOUT_S = 5  # 恢復流程裡的讀取用短逾時,避免記錄器卡住時拖過預算

READ_CMDS = [
    ("3016", "", "heartbeat"),
    ("3012", "", "韌體版本"),
    ("8005", "", "App 開場指紋"),
    ("3037", "", "目前工作模式"),
    ("3031", "&str=all", "完整設定選單"),
    ("3014", "", "全部設定目前值"),
    ("3024", "", "SD 卡狀態"),
    ("2016", "", "錄影秒數 / 是否錄影中"),
    ("2009", "", "最長 / 剩餘錄影時間"),
    ("3017", "", "剩餘空間"),
    ("3019", "", "電量"),
    ("3030", "", "解析度清單"),
    ("2019", "", "live 連結(原廠 App 每次連線都送)"),
    ("3029", "", "WiFi 設定(密碼會遮掉)"),
    ("3015", "", "檔案列表"),
    # 3031 是「查選單」;str=all 只回 5 項。試著用不同 str 問出 3014 裡隱藏項目的選項清單(仍是查詢)
    ("3031", "", "選單(不帶 str)"),
    ("3031", "&str=2003", "選單 str=2003 循環錄影"),
    ("3031", "&str=2011", "選單 str=2011 G-sensor"),
    ("3031", "&str=2006", "選單 str=2006 移動偵測"),
    ("3031", "&str=2012", "選單 str=2012 開機錄影"),
    ("3031", "&str=2004", "選單 str=2004 WDR"),
    ("3031", "&str=2008", "選單 str=2008 日期浮水印"),
    ("3031", "&str=3008", "選單 str=3008 語言"),
    ("3031", "&str=2020", "選單 str=2020 未知"),
    ("3031", "&str=2022", "選單 str=2022 未知"),
]
# W4 原值寫回的項目(使用者 2026-11-15 核准);不含 2002/1002/3008/3009(寫入可能重啟串流)
WRITE_BACK_CMDS = ["2003", "2011", "2006", "2004", "2008", "2012"]
# W5 範圍探測(使用者 2026-11-15 核准):2011 G-sensor、2003 循環錄影各試 0..3 中原值以外的值,再改回原值
RANGE_PROBE_CMDS = ["2011", "2003"]
RANGE_PROBE_VALUES = ["0", "1", "2", "3"]
DIR_PATHS = ["/", "/Novatek/", "/Novatek/Movie/", "/Novatek/RO/", "/Novatek/EMR/", "/Novatek/Photo/", "/DCIM/"]

HREF_RE = re.compile(r"""href=["']([^"']+)""")

host = None
log_lines = []
log_lock = threading.Lock()


def log(msg):
    with log_lock:
        print(msg, flush=True)
        log_lines.append(msg)
        if OUT_DIR:
            with open(os.path.join(OUT_DIR, "log.txt"), "a", encoding="utf-8") as f:
                f.write(msg + "\n")


def save(name, data):
    mode = "wb" if isinstance(data, bytes) else "w"
    with open(os.path.join(OUT_DIR, name), mode) as f:
        f.write(data)


def step(title, fn):
    log(f"\n## {title}")
    started = time.monotonic()
    try:
        return fn()
    except Exception as exc:  # 每一步獨立記錄失敗原因,不中斷後面的步驟
        log(f"ERROR: {type(exc).__name__}: {exc}")
        return None
    finally:
        log(f"({time.monotonic() - started:.1f}s)")


def open_url(url, headers=None, timeout=TIMEOUT_S):
    return urllib.request.urlopen(urllib.request.Request(url, headers=headers or {}), timeout=timeout)


def fetch(url, limit, headers=None):
    """回傳 (status, headers, body);只讀前 limit bytes 就關。"""
    with open_url(url, headers) as resp:
        chunks, total = [], 0
        while total < limit:
            chunk = resp.read(min(256 * 1024, limit - total))
            if not chunk:
                break
            chunks.append(chunk)
            total += len(chunk)
        return resp.status, dict(resp.headers), b"".join(chunks)


def cmd(number, extra="", timeout=TIMEOUT_S):
    with open_url(f"http://{host}/?custom=1&cmd={number}{extra}", timeout=timeout) as resp:
        body = resp.read(2_000_000)
    return body.decode("utf-8", errors="replace")


def tag(text, name):
    m = re.search(rf"<{name}>(.*?)</{name}>", text or "", re.S)
    return m.group(1) if m else None


def settings_map(xml):
    """3014 的 <Cmd>/<Status> 成對清單 → dict。"""
    return dict(re.findall(r"<Cmd>(\d+)</Cmd>\s*<Status>(-?\d+)</Status>", xml))


def redact(xml):
    return re.sub(r"(<([A-Za-z_]*(?:PASS|PWD|KEY)[A-Za-z_]*)>)(.*?)(</\2>)", r"\1***\4", xml, flags=re.I | re.S)


def port_open(port, timeout=2):
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def local_ip_towards(target):
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect((target, 80))  # 只查路由,不送封包
            return s.getsockname()[0]
    except OSError as exc:
        return f"unknown ({exc})"


def detect_host():
    for candidate in CANDIDATE_HOSTS:
        try:
            with socket.create_connection((candidate, 80), timeout=2):
                return candidate
        except OSError:
            continue
    return None


def parse_files(xml):
    files = []
    for block in re.findall(r"<File>(.*?)</File>", xml, re.S):
        files.append({
            "name": tag(block, "NAME") or "",
            "fpath": tag(block, "FPATH") or "",
            "size": int(tag(block, "SIZE") or 0),
            "time": tag(block, "TIME") or "",
            "attr": tag(block, "ATTR") or "",
        })
    return files


def seq_no(name):
    """2026_1115_193949_007A.TS → 7;格式不符回 None。"""
    m = re.search(r"_(\d{3})[A-Z]\.TS$", name, re.I)
    return int(m.group(1)) if m else None


def file_url(fpath):
    # 同 VD:p019b8/C0410d.java:101:去掉 "A:",反斜線換成斜線
    return f"http://{host}" + fpath.replace("A:", "", 1).replace("\\", "/")


def shutil_free():
    stat = os.statvfs(".")
    return stat.f_bavail * stat.f_frsize


def first_jpeg(data):
    start = data.find(b"\xff\xd8\xff")
    end = data.find(b"\xff\xd9", start + 3) if start >= 0 else -1
    return data[start:end + 2] if start >= 0 and end > 0 else None


def grab_mjpeg(name):
    status, headers, body = fetch(f"http://{host}:8192", MJPEG_BYTES)
    frame = first_jpeg(body)
    log(f":8192 -> {status} type={headers.get('Content-Type')} got={len(body)} "
        f"frames={body.count(bytes.fromhex('ffd8ff'))} first_frame={len(frame) if frame else 0} bytes")
    if frame:
        save(f"{name}.jpg", frame)
    return frame is not None


def rtsp_options(path="/xxx.mov"):
    with socket.create_connection((host, 554), timeout=TIMEOUT_S) as s:
        s.sendall(f"OPTIONS rtsp://{host}:554{path} RTSP/1.0\r\nCSeq: 1\r\n\r\n".encode())
        s.settimeout(3)
        return s.recv(2048).decode("utf-8", errors="replace")


def download(url, path, limit=None, budget_s=None):
    """串流寫檔;回傳 (bytes, seconds, completed)。"""
    started = time.monotonic()
    total = 0
    with open_url(url, timeout=15) as resp, open(path, "wb") as f:
        while True:
            if limit is not None and total >= limit:
                return total, time.monotonic() - started, False
            if budget_s is not None and time.monotonic() - started > budget_s:
                return total, time.monotonic() - started, False
            chunk = resp.read(512 * 1024)
            if not chunk:
                return total, time.monotonic() - started, True
            f.write(chunk)
            total += len(chunk)


# ---------- 唯讀 ----------

def read_phase():
    state = {}
    for number, extra, purpose in READ_CMDS:
        def run(number=number, extra=extra):
            xml = cmd(number, extra)
            if number == "3029":
                xml = redact(xml)
            key = number + re.sub(r"\W", "_", extra)
            save(f"cmd_{key}.xml", xml)
            log(xml if len(xml) < 3000 else xml[:3000] + f"\n...(共 {len(xml)} 字,全文在 cmd_{key}.xml)")
            state.setdefault(number, xml)
        step(f"cmd={number}{extra}  {purpose}", run)

    def latency():
        samples = []
        for _ in range(20):
            started = time.monotonic()
            cmd("3016")
            samples.append(time.monotonic() - started)
        log(f"3016 x20: min={min(samples)*1000:.0f}ms avg={sum(samples)/len(samples)*1000:.0f}ms max={max(samples)*1000:.0f}ms")
    step("回應延遲(3016 連打 20 次)", latency)
    step("送過 2019 之後再看 554(RTSP 會不會被打開)", lambda: log(f"554={'open' if port_open(554) else 'closed'}"))

    for path in DIR_PATHS:
        def listing(path=path):
            status, headers, body = fetch(f"http://{host}{path}", 200_000)
            safe = path.strip("/").replace("/", "_") or "root"
            save(f"dir_{safe}.html", body)
            links = HREF_RE.findall(body.decode("utf-8", errors="replace"))[:40]
            log(f"GET {path} -> {status} type={headers.get('Content-Type')} {len(body)} bytes; links={links}")
        step(f"目錄列表 {path}", listing)
    return state


def file_phase(state):
    fresh = try_cmd("3015")  # 寫入測試(尤其 W3 切模式)後會換新一段,重新列檔才知道現在正在錄哪個
    if fresh:
        save("cmd_3015_before_download.xml", fresh)
    listing = fresh or state.get("3015")
    if not listing:
        log("3015 失敗(見上方 ERROR),略過下載相關測試")
        return
    log(f"下載階段使用{'重新列出' if fresh else '讀取階段'}的檔案列表")
    files = parse_files(listing)
    attrs = {}
    for f in files:
        attrs[f["attr"]] = attrs.get(f["attr"], 0) + 1
    folders = sorted({f["fpath"].rsplit("\\", 1)[0] for f in files})
    log(f"\n{len(files)} files; attr 分布={attrs}; 資料夾={folders}")
    movie = sorted((f for f in files if f["name"].upper().endswith(".TS") and seq_no(f["name"]) is not None), key=lambda f: seq_no(f["name"]))
    recording_now, finished = movie[-2:], movie[:-2]  # 流水號最大的兩個是正在錄的前後鏡頭檔
    log(f"正在錄(流水號最大):{[f['name'] for f in recording_now]}")

    def live_head():
        newest = recording_now[-1]
        status, headers, body = fetch(file_url(newest["fpath"]), 1024 * 1024)
        log(f"{newest['name']} -> {status} len={headers.get('Content-Length')} listed={newest['size']} got={len(body)} "
            f"ts_sync={body[:1] == b'G' and body[188:189] == b'G'}")
    if recording_now:
        step("讀正在錄的檔前 1 MB(錄影中能不能存取)", live_head)
    if len(finished) < 2:
        log(f"完成的錄影檔只有 {len(finished)} 個,略過下載相關測試(請先錄超過 7 分鐘再跑)")
        return
    # 最新的一組完成檔:同一個時間戳的 A / B
    newest = finished[-1]
    stamp = newest["name"][:16]
    pair = {f["name"][-4:-3]: f for f in finished if f["name"].startswith(stamp)}
    log(f"選用的檔案組:{ {k: v['name'] for k, v in pair.items()} }")
    locked = [f for f in files if f["attr"] != "32"]
    if locked:
        log(f"非 ATTR 32 的檔案(可能是鎖檔):{[(f['name'], f['attr'], f['fpath']) for f in locked]}")

    for suffix, f in sorted(pair.items()):
        url = file_url(f["fpath"])

        def thumb(url=url, suffix=suffix):
            status, headers, body = fetch(f"{url}?custom=1&cmd=4001", 2_000_000)
            log(f"4001 -> {status} {headers.get('Content-Type')} {len(body)} bytes head={body[:4].hex()}")
            save(f"thumb_{suffix}.jpg" if body[:2] == b"\xff\xd8" else f"thumb_{suffix}.bin", body)
        step(f"縮圖 4001 ({suffix}) {f['name']}", thumb)

        def head_info(url=url, f=f):
            status, headers, body = fetch(url, 188 * 2)
            log(f"GET -> {status} type={headers.get('Content-Type')} len={headers.get('Content-Length')} "
                f"listed={f['size']} accept-ranges={headers.get('Accept-Ranges')} ts_sync={body[:1] == b'G' and body[188:189] == b'G'}")
        step(f"檔頭 ({suffix})", head_info)

    first = pair[sorted(pair)[0]]

    def range_test():
        status, headers, body = fetch(file_url(first["fpath"]), 4096, {"Range": "bytes=1000000-1001023"})
        log(f"Range bytes=1000000-1001023 -> {status} content-range={headers.get('Content-Range')} got={len(body)}")
    step("Range 請求(續傳可行性)", range_test)

    def head():
        req = urllib.request.Request(file_url(first["fpath"]), method="HEAD")
        with urllib.request.urlopen(req, timeout=TIMEOUT_S) as resp:
            log(f"HEAD -> {resp.status} headers={dict(resp.headers)}")
    step("HEAD(VLC 會先問檔案大小)", head)

    def tail_range():
        start = max(first["size"] - 1024 * 1024, 0)
        status, headers, body = fetch(file_url(first["fpath"]), 8192, {"Range": f"bytes={start}-{start + 4095}"})
        log(f"檔尾 Range bytes={start}-{start + 4095} -> {status} content-range={headers.get('Content-Range')} got={len(body)}")
    step("檔尾 Range(VLC 拖時間軸用)", tail_range)

    def concurrent():
        results = {}

        def worker(suffix, f):
            try:
                n, secs, _ = download(file_url(f["fpath"]), os.path.join(OUT_DIR, f"concurrent_{suffix}.tmp"), limit=CONCURRENT_BYTES)
                results[suffix] = f"{n} bytes in {secs:.1f}s = {n / secs / 1e6:.2f} MB/s"
            except Exception as exc:
                results[suffix] = f"ERROR {type(exc).__name__}: {exc}"

        def heartbeat():
            try:
                started = time.monotonic()
                cmd("3016")
                results["heartbeat_during"] = f"{(time.monotonic() - started) * 1000:.0f}ms"
            except Exception as exc:
                results["heartbeat_during"] = f"ERROR {type(exc).__name__}: {exc}"

        threads = [threading.Thread(target=worker, args=(s, f)) for s, f in pair.items()]
        for t in threads:
            t.start()
        time.sleep(1)
        heartbeat()
        for t in threads:
            t.join()
        for name in os.listdir(OUT_DIR):
            if name.endswith(".tmp"):
                os.remove(os.path.join(OUT_DIR, name))
        log(f"同時兩路下載各 {CONCURRENT_BYTES // 1048576} MB:{results}")
    step("同時下載前後鏡頭(並排播放可行性)", concurrent)

    free = shutil_free()
    if free < MIN_FREE_FOR_FULL:
        log(f"手機剩餘空間 {free / 1e9:.1f} GB < {MIN_FREE_FOR_FULL / 1e9:.1f} GB,略過完整下載")
        return
    for suffix, f in sorted(pair.items()):
        def full(f=f, suffix=suffix):
            path = os.path.join(OUT_DIR, f["name"])
            n, secs, completed = download(file_url(f["fpath"]), path, budget_s=FULL_DOWNLOAD_BUDGET_S)
            log(f"{f['name']}: {n}/{f['size']} bytes in {secs:.0f}s = {n / max(secs, 0.001) / 1e6:.2f} MB/s completed={completed}")
        step(f"完整下載 ({suffix}) {f['name']}(給 Mac 測 remux 和前後同步)", full)


def jpeg_size(frame):
    """從 SOF0/SOF2 讀寬高。"""
    i = 2
    while i + 9 < len(frame):
        if frame[i] != 0xFF:
            i += 1
            continue
        marker = frame[i + 1]
        if marker in (0xC0, 0xC2):
            return int.from_bytes(frame[i + 7:i + 9], "big"), int.from_bytes(frame[i + 5:i + 7], "big")
        i += 2 + int.from_bytes(frame[i + 2:i + 4], "big")
    return None


def mjpeg_rate():
    started = time.monotonic()
    total, frames, data = 0, 0, b""
    with open_url(f"http://{host}:8192") as resp:
        while time.monotonic() - started < MJPEG_MEASURE_S:
            chunk = resp.read(64 * 1024)
            if not chunk:
                break
            total += len(chunk)
            frames += chunk.count(b"\xff\xd8\xff")
            if len(data) < 300_000:
                data += chunk
    secs = time.monotonic() - started
    frame = first_jpeg(data)
    log(f"MJPEG {secs:.1f}s:{frames} 張 ≈ {frames / secs:.1f} fps,{total / secs / 1e6:.2f} MB/s,"
        f"解析度={jpeg_size(frame) if frame else '?'}")


def push_listener(stop):
    """全程在背景連著 3333(只收不送),把每則推播加上時間記下來。"""
    buffer = b""
    try:
        with socket.create_connection((host, 3333), timeout=TIMEOUT_S) as s:
            s.settimeout(1)
            log("[3333] 已連上,開始背景聽")
            while not stop.is_set():
                try:
                    chunk = s.recv(4096)
                except socket.timeout:
                    continue
                if not chunk:
                    log("[3333] 對方關閉連線")
                    break
                with open(os.path.join(OUT_DIR, "push_3333.bin"), "ab") as raw:
                    raw.write(chunk)
                buffer += chunk
                messages = re.findall(rb"<Function>.*?</Function>", buffer, re.S)
                for message in messages:
                    log(f"[3333 {time.strftime('%H:%M:%S')}] {message.decode('utf-8', 'replace').replace(chr(10), ' ')}")
                if messages:
                    buffer = buffer[buffer.rfind(b"</Function>") + 11:]
                elif not buffer.strip():
                    buffer = b""  # 只剩換行或空白,不記
                elif b"<" not in buffer or len(buffer) > 4096:  # XML 可能分段送達:有 "<" 就先留著等下一段
                    log(f"[3333 {time.strftime('%H:%M:%S')}] 非 <Function> 格式原始資料:{buffer[:300]!r}")
                    buffer = b""
    except Exception as exc:
        log(f"[3333] 背景聽失敗:{type(exc).__name__}: {exc}")


def stream_phase():
    step("MJPEG :8192", lambda: grab_mjpeg("mjpeg_now"))
    step(f"MJPEG 量 {MJPEG_MEASURE_S} 秒 fps / 解析度", mjpeg_rate)

    def rtsp():
        if not port_open(554):
            log("554 沒開,略過")
            return
        log(rtsp_options())
    step("RTSP OPTIONS(唯讀)", rtsp)



# ---------- 寫入(--writes,使用者已核准) ----------

def try_cmd(number, extra="", timeout=TIMEOUT_S):
    """回傳回應字串,失敗回 None(記 log),給還原流程用,不讓單一失敗中斷還原。"""
    try:
        return cmd(number, extra, timeout)
    except Exception as exc:
        log(f"  cmd={number}{extra} 失敗:{type(exc).__name__}: {exc}")
        return None


def recording_seconds(timeout=TIMEOUT_S):
    xml = try_cmd("2016", timeout=timeout)
    value = tag(xml, "Value") if xml else None
    return int(value) if value and value.lstrip("-").isdigit() else None


def counter_advancing(samples):
    """相鄰兩個樣本有嚴格遞增才算在錄。換段歸零([179, 2, 5])靠第三個樣本判斷。"""
    known = [v for v in samples if v is not None]
    return any(b > a for a, b in zip(known, known[1:]))


def is_recording(timeout=TIMEOUT_S):
    """3037 == 1、3014 的 2016 旗標 == 1,而且 2016 秒數在幾秒內有增加。讀不到模式或旗標就直接回 False。"""
    mode = try_cmd("3037", timeout=timeout)
    mode_value = tag(mode, "Value") if mode else None
    flags = try_cmd("3014", timeout=timeout) if mode else None
    flag = settings_map(flags).get("2016") if flags else None
    if mode_value is None or flag is None:
        log(f"  錄影檢查:3037={mode_value} 3014.2016={flag}(讀不到,判定未確認)")
        return False
    samples = [recording_seconds(timeout)]
    for _ in range(2):
        time.sleep(3)
        samples.append(recording_seconds(timeout))
        if counter_advancing(samples):
            break
    rising = counter_advancing(samples)
    log(f"  錄影檢查:3037={mode_value} 3014.2016={flag} 2016 秒數 {samples}")
    return mode_value == "1" and flag == "1" and rising


def ensure_recording(budget_s=RECOVERY_BUDGET_S):
    """W3 核准的恢復流程:3001 par=1,必要時 2001 par=1;每步前檢查預算,寫入指令的逾時不超過剩餘時間。"""
    deadline = time.monotonic() + budget_s
    remaining = lambda: deadline - time.monotonic()
    attempt = 0
    while remaining() > 0:
        attempt += 1
        log(f"  恢復錄影 第 {attempt} 次(剩 {remaining():.0f} 秒)")
        mode = try_cmd("3037", timeout=RECOVERY_CALL_TIMEOUT_S)
        if (not mode or tag(mode, "Value") != "1") and remaining() > 0:
            r = try_cmd("3001", "&par=1", timeout=max(3, min(SLOW_TIMEOUT_S, remaining())))
            log(f"  3001 par=1 -> Status {tag(r, 'Status') if r else '無回應'}")
            time.sleep(3)
        if remaining() <= 0:
            break
        if is_recording(RECOVERY_CALL_TIMEOUT_S):
            return True
        if remaining() <= 0:
            break
        r = try_cmd("2001", "&par=1", timeout=max(3, min(SLOW_TIMEOUT_S, remaining())))
        log(f"  2001 par=1 -> Status {tag(r, 'Status') if r else '無回應'}")
        time.sleep(3)
        if remaining() > 0 and is_recording(RECOVERY_CALL_TIMEOUT_S):
            return True
    log(f"  恢復流程用完 {budget_s} 秒預算,共 {attempt} 輪,無法確認錄影")
    return False


def writes_allowed(state, baseline):
    fingerprint = tag(state.get("8005", ""), "String") or ""
    reasons = []
    if not fingerprint.startswith(RX5_FINGERPRINT):
        reasons.append(f"8005 指紋不符({fingerprint[:40]!r})")
    for key in ("2001", "2016", "3028"):
        if key not in baseline:
            reasons.append(f"3014 沒有 {key}")
    if tag(state.get("3037", ""), "Value") != "1":
        reasons.append("3037 不是 1(不在錄影模式)")
    if reasons:
        log(f"\n## 寫入測試全部略過:{';'.join(reasons)}")
        return False
    return True


def write_phase(state, baseline):
    """順序:W1 → W4 → W5 → W2 → 確認還原 → W3。W3 的恢復錄影放最後,一併涵蓋前面所有寫入。"""
    log("\n>>> 開始寫入測試:請讓 a-Shell 留在前景、不要鎖螢幕 <<<")

    def time_sync():
        now = time.localtime()
        d = cmd("3005", f"&str={time.strftime('%Y-%m-%d', now)}")
        t = cmd("3006", f"&str={time.strftime('%H:%M:%S', now)}")
        log(f"3005 -> Status {tag(d, 'Status')};3006 -> Status {tag(t, 'Status')};設定為 {time.strftime('%Y-%m-%d %H:%M:%S', now)}")
        save("w1_time_sync.xml", d + "\n" + t)
    step("W1 校時 3005/3006", time_sync)

    def write_back_same():
        for number in WRITE_BACK_CMDS:
            current = baseline.get(number)
            if current is None:
                log(f"{number}: 3014 沒有這項,略過")
                continue
            r = try_cmd(number, f"&par={current}")
            after = settings_map(try_cmd("3014") or "")
            log(f"{number} par={current}(原值)-> Status {tag(r, 'Status') if r else '無回應'};"
                f"讀回 {after.get(number)};錄影旗標 2016={after.get('2016')}")
            if after.get(number) != current:
                fix = try_cmd(number, f"&par={current}")
                log(f"  讀回值不同,再寫一次原值 -> Status {tag(fix, 'Status') if fix else '無回應'}")
    step("W4 原值寫回(測可寫性,設定不變)", write_back_same)

    def range_probe():
        for number in RANGE_PROBE_CMDS:
            original = baseline.get(number)
            if original is None:
                log(f"{number}: 3014 沒有這項,略過")
                continue
            try:
                for value in [v for v in RANGE_PROBE_VALUES if v != original]:
                    r = try_cmd(number, f"&par={value}")
                    time.sleep(1)
                    readback = settings_map(try_cmd("3014") or "").get(number)
                    log(f"{number} par={value} -> Status {tag(r, 'Status') if r else '無回應'};讀回 {readback}")
            finally:
                for attempt in range(1, 6):
                    r = try_cmd(number, f"&par={original}")
                    time.sleep(1)
                    readback = settings_map(try_cmd("3014") or "").get(number)
                    log(f"還原 {number} par={original} 第 {attempt} 次 -> Status {tag(r, 'Status') if r else '無回應'};讀回 {readback}")
                    if readback == original:
                        break
    step("W5 設定範圍探測 2011 / 2003(試完改回原值)", range_probe)

    def pip_switch():
        original = baseline["3028"]  # writes_allowed 已確認存在
        log(f"3028 原值(讀取階段)= {original}")
        try:
            for value in ["0", "1", "3"]:
                r = cmd("3028", f"&par={value}")
                log(f"3028 par={value} -> Status {tag(r, 'Status')}")
                time.sleep(2)
                try:
                    grab_mjpeg(f"w2_pip_{value}")
                except Exception as exc:
                    log(f"  MJPEG 失敗:{type(exc).__name__}: {exc}")
        finally:
            for attempt in range(1, 6):
                r = try_cmd("3028", f"&par={original}")
                time.sleep(2)
                now_value = settings_map(try_cmd("3014") or "").get("3028")
                log(f"還原 3028 par={original} 第 {attempt} 次 -> Status {tag(r, 'Status') if r else '無回應'};讀回 {now_value}")
                if now_value == original:
                    break
    step("W2 3028 切即時畫面", pip_switch)

    def verify_restored():
        targets = RANGE_PROBE_CMDS + ["3028"]
        for attempt in range(1, 4):
            now = settings_map(try_cmd("3014") or "")
            if not now:  # 不知道現值就不寫:核准範圍是「不同才寫回」
                log(f"第 {attempt} 次檢查 2011 / 2003 / 3028:3014 讀不到,這次不寫回")
                time.sleep(2)
                continue
            wrong = {k: now.get(k) for k in targets if baseline.get(k) is not None and k in now and now[k] != baseline[k]}
            log(f"第 {attempt} 次檢查 2011 / 2003 / 3028 是否回到原值:{'全部正確' if not wrong else wrong}")
            if not wrong:
                return
            for key in wrong:
                r = try_cmd(key, f"&par={baseline[key]}")
                log(f"  再寫回 {key} par={baseline[key]} -> Status {tag(r, 'Status') if r else '無回應'}")
            time.sleep(2)
    step("確認探測過的設定都已還原", verify_restored)

    def playback_roundtrip():
        try:
            r = cmd("3001", "&par=2", timeout=SLOW_TIMEOUT_S)
            log(f"3001 par=2 -> Status {tag(r, 'Status')}")
            time.sleep(3)
            mode = try_cmd("3037")
            open554 = port_open(554)
            log(f"playback 中 3037={tag(mode, 'Value') if mode else '無回應'} 554={'open' if open554 else 'closed'}")
            if open554:
                try:
                    log(rtsp_options())
                except Exception as exc:
                    log(f"  RTSP OPTIONS 失敗:{type(exc).__name__}: {exc}")
            listing = try_cmd("3015")
            if listing:
                log(f"playback 中 3015 共 {len(parse_files(listing))} 個檔")
        finally:
            ok = ensure_recording()
            log("W3 結果:已恢復錄影" if ok else "W3 結果:!!! 無法確認恢復錄影 !!!")
    step("W3 3001 切 playback 再切回錄影", playback_roundtrip)


def final_check(baseline):
    """結束前確認記錄器狀態,印醒目結論。"""
    recording = is_recording()
    now = settings_map(try_cmd("3014") or "")
    if not baseline:
        changed = "讀取階段的 3014 失敗,無法比對"
    elif now:
        changed = {k: (baseline.get(k), now.get(k)) for k in set(baseline) | set(now)
                   if baseline.get(k) != now.get(k) and k not in ("2016", "2001")}
    else:
        changed = "3014 讀不到,無法比對"
    lines = ["", "=" * 40]
    if recording:
        lines.append("RECORDING OK:記錄器在錄影中")
    else:
        lines.append("!!! NOT RECORDING:記錄器沒在錄影 !!!")
        lines.append("請把記錄器斷電重開(熄火再發車),再確認錄影燈")
    lines.append(f"跟開始時不同的設定:{changed if changed else '無'}")
    lines.append("=" * 40)
    for line in lines:
        log(line)
    return lines


def make_zip():
    archive = OUT_DIR + ".zip"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_STORED) as z:
        for name in sorted(os.listdir(OUT_DIR)):
            z.write(os.path.join(OUT_DIR, name), os.path.join(OUT_DIR, name))
    return archive


def main():
    global host, OUT_DIR
    OUT_DIR = f"rx5_field_{time.strftime('%Y%m%d_%H%M%S')}"
    os.makedirs(OUT_DIR)
    banner = []
    print("提醒:跑完前讓 a-Shell 留在前景、螢幕不要鎖。", flush=True)
    try:
        host = ARGS[0] if ARGS else detect_host()
        log(f"# RX5 field test  {time.strftime('%Y-%m-%d %H:%M:%S')}  writes={'ON' if ALLOW_WRITES else 'off'}  out={OUT_DIR}")
        for candidate in CANDIDATE_HOSTS:
            log(f"route to {candidate}: local={local_ip_towards(candidate)}")
        if host is None:
            log("候選 IP 的 port 80 都沒開:看 iPhone Wi-Fi ⓘ 的「路由器」,用 python3 rx5_field_test.py <IP> 重跑")
            return
        log(f"host={host}")
        step("TCP ports", lambda: log(", ".join(f"{p}:{'open' if port_open(p) else 'closed'}" for p in PORTS)))
        stop_push = threading.Event()
        push_thread = threading.Thread(target=push_listener, args=(stop_push,), daemon=True)
        push_thread.start()
        state = read_phase()
        baseline = settings_map(state.get("3014", ""))
        stream_phase()
        if ALLOW_WRITES and writes_allowed(state, baseline):
            write_phase(state, baseline)
        step("下載相關測試", lambda: file_phase(state))
        step("最後狀態 3014 / 3015", lambda: (save("final_3014.xml", cmd("3014")), save("final_3015.xml", cmd("3015"))))
        banner = step("最後確認錄影狀態", lambda: final_check(baseline)) or []
        stop_push.set()
        push_thread.join(timeout=3)
    finally:
        try:
            archive = make_zip()
            print(f"\n完成。把 {archive} AirDrop 回 Mac。", flush=True)
        except Exception as exc:
            print(f"\n打包失敗({type(exc).__name__}: {exc}),請直接 AirDrop 資料夾 {OUT_DIR}", flush=True)
        for line in banner:
            print(line, flush=True)


if __name__ == "__main__":
    main()
