"""RX5 即時畫面探測(2026-11-16)。

問題:iPhone App 連 :8192 拿到 Content-Type image/jpeg(單張),
但 2026-11-16 實測同一支手機用 Python 連,拿到的是 multipart 即時串流。
這支一次只換一個 request header,找出記錄器是看哪個 header 決定回單張還是串流。
注意:urllib 一律送 Connection: close,keep-alive 這個差異這裡測不到。

預設全程唯讀(只 GET :8192 和讀取類指令)。
--writes 會多做一步:送 2015 par=1(原廠 App 開畫面前會送的「重啟串流」)再測一次。
2015 還沒核准,沒有 Cheng 同意不要帶 --writes。

用法(iPhone a-Shell,和 rx5_field_test.py 放同一個資料夾,記錄器錄影中、原廠 App 關掉):
    python3 rx5_live_probe.py
結果打包成 rx5_live_<時間>.zip。
"""

import os
import time

import rx5_field_test as ft

PROBE_BYTES = 200 * 1024
GAP_S = 3  # 記錄器同時只收一個用戶端,剛關就連會被斷

IPHONE = {
    "User-Agent": "RX5App/1 CFNetwork/3860.100.1 Darwin/27.0.0",
    "Accept": "*/*",
    "Accept-Language": "zh-TW,zh-Hant;q=0.9",
    "Accept-Encoding": "gzip, deflate, br",
    "Connection": "keep-alive",
}

# (名稱, headers);None 表示用 Python 預設
VARIANTS = [
    ("python_default", None),
    ("iphone_all", IPHONE),
    ("only_ua_iphone", {"User-Agent": IPHONE["User-Agent"]}),
    ("only_gzip", {"Accept-Encoding": IPHONE["Accept-Encoding"]}),
    ("only_accept_lang", {"Accept": "*/*", "Accept-Language": IPHONE["Accept-Language"]}),
    ("iphone_but_python_ua", {**IPHONE, "User-Agent": "Python-urllib/3.12"}),
    ("iphone_but_identity", {**IPHONE, "Accept-Encoding": "identity"}),
]


def probe(name, headers):
    status, resp_headers, body = ft.fetch(f"http://{ft.host}:8192", PROBE_BYTES, headers)
    frames = body.count(b"\xff\xd8\xff")
    ctype = resp_headers.get("Content-Type")
    kind = "串流" if ctype and ctype.startswith("multipart") else "單張或其他"
    ft.log(f"{name}: {status} type={ctype} got={len(body)} frames={frames} → {kind}")
    ft.save(f"{name}_headers.txt", "\n".join(f"{k}: {v}" for k, v in resp_headers.items()))
    if body:
        ft.save(f"{name}_head.bin", body[:8192])
    return kind


def run_variants(prefix=""):
    for name, headers in VARIANTS:
        ft.step(f"{prefix}{name}", lambda n=name, h=headers: probe(prefix + n, h))
        time.sleep(GAP_S)


def main():
    ft.OUT_DIR = f"rx5_live_{time.strftime('%Y%m%d_%H%M%S')}"
    os.makedirs(ft.OUT_DIR)
    banner = []
    print("提醒:跑完前讓 a-Shell 留在前景、螢幕不要鎖。約 1 分鐘。", flush=True)
    try:
        ft.host = ft.ARGS[0] if ft.ARGS else ft.detect_host()
        ft.log(f"# RX5 live probe  {time.strftime('%Y-%m-%d %H:%M:%S')}  writes={'ON' if ft.ALLOW_WRITES else 'off'}")
        if ft.host is None:
            ft.log("找不到記錄器:確認手機連上記錄器 WiFi")
            return
        baseline = ft.settings_map(ft.try_cmd("3014") or "")
        ft.log(f"3037={ft.tag(ft.try_cmd('3037') or '', 'Value')} 錄影中={ft.is_recording()}")
        run_variants()
        if ft.ALLOW_WRITES:
            ft.log("\n>>> 送 2015 par=1(重啟串流)後再測 <<<")
            r = ft.try_cmd("2015", "&par=1", timeout=ft.SLOW_TIMEOUT_S)
            ft.log(f"2015 par=1 -> Status {ft.tag(r, 'Status') if r else '無回應'}")
            time.sleep(1.5)
            run_variants("after2015_")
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
