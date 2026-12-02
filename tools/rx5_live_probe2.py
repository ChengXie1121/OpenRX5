"""RX5 即時畫面探測第 2 輪(2026-11-16)。全程唯讀:只連 :8192 和讀取類指令。

第 1 輪結果:7 種 header 組合用 urllib 連 8192 全部拿到 multipart 串流,header 不是原因。
這輪用 raw socket 測 urllib 測不到的情境:
  A. Connection: keep-alive(URLSession 預設;urllib 一律送 close)
  B. 第一條 8192 還開著時,再開第二條(App 的畫面任務如果重啟太快會這樣)
  C. 8192 跟 port 80 的讀取指令同時進行(App 進即時頁時會同時讀 3014 / 2016)
  D. 關掉後馬上(0.1 秒)重連

用法(iPhone a-Shell,和 rx5_field_test.py 放同一個資料夾,記錄器錄影中、原廠 App 關掉):
    python3 rx5_live_probe2.py
結果打包成 rx5_live2_<時間>.zip。
"""

import os
import socket
import threading
import time

import rx5_field_test as ft

GAP_S = 3
READ_BYTES = 64 * 1024
IPHONE_LINES = [
    "User-Agent: RX5App/1 CFNetwork/3860.100.1 Darwin/27.0.0",
    "Accept: */*",
    "Accept-Language: zh-TW,zh-Hant;q=0.9",
    "Accept-Encoding: gzip, deflate, br",
]


def open_raw(connection="keep-alive"):
    s = socket.create_connection((ft.host, 8192), timeout=ft.TIMEOUT_S)
    lines = ["GET / HTTP/1.1", f"Host: {ft.host}:8192", *IPHONE_LINES, f"Connection: {connection}", "", ""]
    s.sendall("\r\n".join(lines).encode())
    return s


def read_head(s, limit=READ_BYTES):
    data = b""
    try:
        while len(data) < limit:
            chunk = s.recv(16384)
            if not chunk:
                break
            data += chunk
    except socket.timeout:
        pass
    return data


def describe(name, data):
    head, _, body = data.partition(b"\r\n\r\n")
    status = head.split(b"\r\n", 1)[0].decode(errors="replace")
    ctype = next((l.split(b":", 1)[1].strip().decode() for l in head.split(b"\r\n")
                  if l.lower().startswith(b"content-type:")), None)
    kind = "串流" if ctype and ctype.startswith("multipart") else ("單張" if ctype == "image/jpeg" else "其他/無回應")
    ft.log(f"{name}: {status!r} type={ctype} got={len(data)} frames={data.count(bytes.fromhex('ffd8ff'))} → {kind}")
    ft.save(f"{name}_head.bin", data[:8192])
    return kind


def case_keepalive():
    s = open_raw("keep-alive")
    try:
        describe("A_keepalive", read_head(s))
    finally:
        s.close()


def case_close_raw():
    s = open_raw("close")
    try:
        describe("A0_close_raw", read_head(s))
    finally:
        s.close()


def case_second_client():
    first = open_raw()
    try:
        describe("B1_first", read_head(first, 16 * 1024))  # 先確認第一條在送串流,連線保持開著
        second = open_raw()
        try:
            describe("B2_second_while_first_open", read_head(second))
        finally:
            second.close()
    finally:
        first.close()


def case_parallel_cmd():
    results = {}

    def reader():
        results["3014"] = ft.try_cmd("3014") is not None
        results["2016"] = ft.try_cmd("2016") is not None

    t = threading.Thread(target=reader)
    t.start()
    s = open_raw()
    try:
        describe("C_with_port80_reads", read_head(s))
    finally:
        s.close()
    t.join()
    ft.log(f"同時的 port 80 讀取:{results}")


def case_quick_reconnect():
    s = open_raw()
    describe("D1_before", read_head(s, 16 * 1024))
    s.close()
    time.sleep(0.1)
    try:
        s = open_raw()
        try:
            describe("D2_reconnect_0.1s", read_head(s))
        finally:
            s.close()
    except OSError as exc:
        ft.log(f"D2_reconnect_0.1s: {type(exc).__name__}: {exc}")


def main():
    ft.OUT_DIR = f"rx5_live2_{time.strftime('%Y%m%d_%H%M%S')}"
    os.makedirs(ft.OUT_DIR)
    banner = []
    print("提醒:跑完前讓 a-Shell 留在前景、螢幕不要鎖。約 1 分鐘。", flush=True)
    try:
        ft.host = ft.ARGS[0] if ft.ARGS else ft.detect_host()
        ft.log(f"# RX5 live probe 2  {time.strftime('%Y-%m-%d %H:%M:%S')}  (唯讀)")
        if ft.host is None:
            ft.log("找不到記錄器:確認手機連上記錄器 WiFi")
            return
        baseline = ft.settings_map(ft.try_cmd("3014") or "")
        ft.log(f"錄影中={ft.is_recording()}")
        for title, fn in [("A0 raw + close", case_close_raw), ("A keep-alive", case_keepalive),
                          ("B 第一條沒關又開第二條", case_second_client), ("C 同時讀 port 80", case_parallel_cmd),
                          ("D 0.1 秒內重連", case_quick_reconnect)]:
            ft.step(title, fn)
            time.sleep(GAP_S)
        banner = ft.step("最後確認錄影狀態", lambda: ft.final_check(baseline)) or []
    finally:
        try:
            print(f"\n完成。把 {ft.make_zip()} 傳回 Mac。", flush=True)
        except Exception as exc:
            print(f"\n打包失敗({type(exc).__name__}: {exc}),請直接傳資料夾 {ft.OUT_DIR}", flush=True)
        for line in banner:
            print(line, flush=True)


if __name__ == "__main__":
    main()
