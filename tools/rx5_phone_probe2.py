"""RX5 唯讀探測第二輪(手機版):縮圖、部分下載、Range、MJPEG、3333 推播。

在 iPhone 的 a-Shell 用 `python3 rx5_phone_probe2.py` 執行(同 rx5_phone_probe.py 的資料夾)。
全部唯讀:只有 GET 檔案列表 / 縮圖 / 檔案前幾 MB / 串流,以及被動聽 TCP 3333(不送任何資料)。
結果放在 rx5_out2/ 資料夾,用「檔案」App 長按壓縮後傳回 Mac。
"""

import os
import re
import socket
import sys
import time
import urllib.request

HOST = sys.argv[1] if len(sys.argv) > 1 else "192.168.1.254"
TIMEOUT_S = 8
OUT_DIR = "rx5_out2"
SAMPLE_BYTES = 4 * 1024 * 1024  # 1080p TS 約 12 Mbps,4 MB ≈ 2.7 秒,足夠含 I-frame
MJPEG_BYTES = 400 * 1024
PUSH_LISTEN_S = 20

log_lines = []


def log(msg):
    print(msg, flush=True)
    log_lines.append(msg)


def save(name, data):
    with open(os.path.join(OUT_DIR, name), "wb") as f:
        f.write(data)


def fetch(url, limit, headers=None):
    """回傳 (status, headers dict, body bytes);只讀前 limit bytes 就關。"""
    req = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(req, timeout=TIMEOUT_S) as resp:
        body = b""
        while len(body) < limit:
            chunk = resp.read(min(256 * 1024, limit - len(body)))
            if not chunk:
                break
            body += chunk
        return resp.status, dict(resp.headers), body


def step(title, fn):
    log(f"\n## {title}")
    started = time.monotonic()
    try:
        fn()
    except Exception as exc:  # 每一步獨立記錄失敗原因,不中斷後面的步驟
        log(f"ERROR: {type(exc).__name__}: {exc}")
    log(f"({time.monotonic() - started:.1f}s)")


def list_files():
    _, _, body = fetch(f"http://{HOST}/?custom=1&cmd=3015", 2_000_000)
    save("3015.xml", body)
    text = body.decode("utf-8", errors="replace")
    files = []
    for block in re.findall(r"<File>(.*?)</File>", text, re.S):
        get = lambda tag: (re.search(rf"<{tag}>(.*?)</{tag}>", block, re.S) or [None, ""])[1]
        files.append({"name": get("NAME"), "fpath": get("FPATH"), "size": int(get("SIZE") or 0), "attr": get("ATTR")})
    return files


def to_url(fpath):
    # 同 VD:p019b8/C0410d.java:101 的做法:去掉 "A:",反斜線換成斜線
    path = fpath.replace("A:", "", 1).replace("\\", "/")
    return f"http://{HOST}{path}"


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    log(f"# RX5 phone probe 2  host={HOST}  {time.strftime('%Y-%m-%d %H:%M:%S')}")

    files = []

    def do_list():
        files.extend(list_files())
        log(f"{len(files)} files; attrs={sorted(set(f['attr'] for f in files))}")

    step("3015 檔案列表", do_list)
    if len(files) < 3:
        log("檔案太少,略過下載相關步驟")
    else:
        # 最後兩個是正在錄的前後鏡頭檔,避開;挑最舊的一組 A / B
        done = files[:-2]
        pick = {}
        for f in done:
            suffix = os.path.splitext(f["name"])[0][-1:]
            pick.setdefault(suffix, f)
        for suffix, f in sorted(pick.items()):
            url = to_url(f["fpath"])

            def do_thumb(url=url, suffix=suffix):
                status, headers, body = fetch(f"{url}?custom=1&cmd=4001", 2_000_000)
                log(f"{url}?custom=1&cmd=4001 -> {status} {headers.get('Content-Type')} {len(body)} bytes, head={body[:4].hex()}")
                save(f"thumb_{suffix}.bin", body)

            def do_sample(url=url, suffix=suffix, f=f):
                status, headers, body = fetch(url, SAMPLE_BYTES)
                log(f"{url} -> {status} type={headers.get('Content-Type')} len={headers.get('Content-Length')} "
                    f"accept-ranges={headers.get('Accept-Ranges')} listed_size={f['size']} got={len(body)} "
                    f"ts_sync={body[:1] == b'G' and body[188:189] == b'G'}")
                save(f"sample_{suffix}.ts", body)

            def do_range(url=url):
                status, headers, body = fetch(url, 4096, {"Range": "bytes=1000000-1001023"})
                log(f"Range bytes=1000000-1001023 -> {status} content-range={headers.get('Content-Range')} got={len(body)}")

            step(f"縮圖 4001 ({suffix}) {f['name']}", do_thumb)
            step(f"下載前 {SAMPLE_BYTES // 1048576} MB ({suffix}) {f['name']}", do_sample)
            if suffix == sorted(pick)[0]:
                step("Range 請求(續傳可行性)", do_range)

    def do_mjpeg():
        status, headers, body = fetch(f"http://{HOST}:8192", MJPEG_BYTES)
        log(f":8192 -> {status} type={headers.get('Content-Type')} got={len(body)} jpeg_frames={body.count(bytes.fromhex('ffd8ff'))}")
        save("mjpeg_8192.bin", body)

    step("MJPEG :8192(讀 400 KB 就關)", do_mjpeg)

    def do_push():
        received = b""
        with socket.create_connection((HOST, 3333), timeout=TIMEOUT_S) as s:
            s.settimeout(1)
            end = time.monotonic() + PUSH_LISTEN_S
            while time.monotonic() < end:
                try:
                    chunk = s.recv(4096)
                except socket.timeout:
                    continue
                if not chunk:
                    log("對方關閉連線")
                    break
                received += chunk
        log(f"3333 被動聽 {PUSH_LISTEN_S}s,收到 {len(received)} bytes: {received[:500]!r}")
        save("push_3333.bin", received)

    step(f"TCP 3333 被動聽 {PUSH_LISTEN_S} 秒(只收不送)", do_push)

    with open(os.path.join(OUT_DIR, "log.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(log_lines))
    print(f"\n完成,結果在 {OUT_DIR}/")


if __name__ == "__main__":
    main()
