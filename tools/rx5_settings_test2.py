"""RX5 設定測試第 2 輪(W7,2026-11-17 Cheng 核准「設定的腳本也一起做」)。

要回答兩件事:
  A. 即時畫面連線開著時送 3028,畫面會不會在同一條連線上直接換(還是要重連)?(錄影中做,不停錄)
  B. 停錄後,下面這些設定改了會不會生效?每項只改一次、讀回、立刻改回原值:
       2003 循環錄影、2007 錄音、2004 WDR、2008 日期浮水印、2012 開機錄影、2006 移動偵測、3007 自動關機
     2011 G-sensor 已在 W6 證實,這輪不碰。
     不碰:2002 / 1002 解析度、2005、2020–2024、3008 語言、3009、3033(意思不明或會重啟串流),
     也不送 3010 格式化、3011 回復預設、刪檔、WiFi、韌體。
安全機制:
  - 沒確認停錄,B 段一個設定都不改,直接恢復錄影。
  - 任何一項改回原值沒確認成功,剩下的項目全部不做(A 段 3028 沒改回,B 段整段不做)。
  - 恢復錄影前(還在停錄,改設定才有效)再把所有改過的項目跟開始時比一次,不同就再寫回;現值讀不到就不寫。
  - 結束一定跑恢復錄影,最後印 RECORDING OK 或 NOT RECORDING;還原不了的設定會用 !!! 大字列出原值和怎麼手動改回。

用法(iPhone a-Shell,和 rx5_field_test.py 放同一個資料夾,機車停好、電源開著、原廠 App 關掉):
    python3 rx5_settings_test2.py            # 只做唯讀檢查,印出會做什麼
    python3 rx5_settings_test2.py --writes   # 真的跑(約 2 分鐘,其中約 1 分鐘不錄影)
結果打包成 rx5_settings2_<時間>.zip。
"""

import os
import socket
import threading
import time

import rx5_field_test as ft

STOP_SETTLE_S = 3
RESTORE_ATTEMPTS = 5
VERIFY_ROUNDS = 3
READBACK_POLL_S = 0.3
READBACK_LIMIT_S = 5
LIVE_BEFORE_S = 3
LIVE_AFTER_S = 5
LIVE_PORT = 8192

# (指令, 名稱, 允許的值);新值一律從允許的值裡挑一個不等於原值的
TARGETS = [
    ("2003", "循環錄影", ["1", "2", "3"]),  # 不試 0:關掉循環錄影,卡滿會停錄
    ("2007", "錄音", ["0", "1"]),
    ("2004", "WDR", ["0", "1"]),
    ("2008", "日期浮水印", ["0", "1"]),
    ("2012", "開機錄影", ["0", "1"]),
    ("2006", "移動偵測", ["0", "1"]),
    ("3007", "自動關機", ["0", "3"]),  # 3 = 10 分鐘(推測),只試最長的,而且馬上改回
]


def read_settings():
    return ft.settings_map(ft.try_cmd("3014") or "")


def pick_new_value(original, allowed):
    for value in allowed:
        if value != original:
            return value
    return None


# ---------- A. 串流中切 3028 ----------

def open_live():
    s = socket.create_connection((ft.host, LIVE_PORT), timeout=ft.TIMEOUT_S)
    request = (f"GET / HTTP/1.1\r\nHost: {ft.host}:{LIVE_PORT}\r\nUser-Agent: Python-urllib/3.12\r\n"
               "Accept-Encoding: identity\r\nConnection: close\r\n\r\n")
    s.sendall(request.encode())
    s.settimeout(2)
    return s


def read_for(s, seconds):
    """讀 seconds 秒;回傳 (資料, 是否被對方關掉)。"""
    data, closed = b"", False
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        try:
            chunk = s.recv(65536)
        except socket.timeout:
            continue
        if not chunk:
            closed = True
            break
        data += chunk
    return data, closed


def jpegs(data):
    frames, start = [], data.find(b"\xff\xd8\xff")
    while start != -1:
        end = data.find(b"\xff\xd9", start + 2)
        if end == -1:
            break
        frames.append(data[start:end + 2])
        start = data.find(b"\xff\xd8\xff", end + 2)
    return frames


def live_switch(original):
    new_value = "0" if original != "0" else "2"
    s = open_live()
    try:
        before, closed_before = read_for(s, LIVE_BEFORE_S)
        head = before.split(b"\r\n", 1)[0].decode(errors="replace")
        frames_before = jpegs(before)
        ft.log(f"切換前:{head!r} {len(before)} bytes,{len(frames_before)} 張,被關={closed_before}")
        if frames_before:
            ft.save("A_before.jpg", frames_before[-1])
        sent_at = time.monotonic()
        r = ft.try_cmd("3028", f"&par={new_value}")
        ft.log(f"3028 par={new_value}(連線開著)-> Status {ft.tag(r, 'Status') if r else '無回應'}")
        timing = {}
        poller = threading.Thread(target=time_readback, args=(new_value, sent_at, timing))
        poller.start()
        after, closed_after = read_for(s, LIVE_AFTER_S)
        poller.join()
        if "seconds" in timing:
            ft.log(f"3014 讀回 3028={new_value} 花了 {timing['seconds']:.1f} 秒(讀了 {timing['reads']} 次)")
        else:
            ft.log(f"3014 在 {READBACK_LIMIT_S} 秒內沒有變成 {new_value}(最後讀到 {timing.get('last')})")
        frames_after = jpegs(after)
        ft.log(f"切換後同一條連線:{len(after)} bytes,{len(frames_after)} 張,被關={closed_after}")
        for i, frame in enumerate(frames_after[:1] + frames_after[-1:]):
            ft.save(f"A_after_{'first' if i == 0 else 'last'}.jpg", frame)
    finally:
        s.close()
    time.sleep(1)
    s = open_live()  # 對照組:重連後拿到的畫面
    try:
        data, _ = read_for(s, 2)
        frames = jpegs(data)
        ft.log(f"重連後:{len(frames)} 張")
        if frames:
            ft.save("A_reconnect.jpg", frames[-1])
    finally:
        s.close()


def time_readback(expected, sent_at, out):
    """3028 寫入後 3014 多久會反映新值(App 的讀回等待要用這個數字)。"""
    reads = 0
    while time.monotonic() - sent_at < READBACK_LIMIT_S:
        value = read_settings().get("3028")
        reads += 1
        out["last"], out["reads"] = value, reads
        if value == expected:
            out["seconds"] = time.monotonic() - sent_at
            return
        time.sleep(READBACK_POLL_S)


def restore_value(key, original):
    """W6 的還原流程:讀到現值才寫,不知道現值就不寫。"""
    for attempt in range(1, RESTORE_ATTEMPTS + 1):
        current = read_settings().get(key)
        if current == original:
            ft.log(f"  {key} 已是原值 {original}")
            return True
        if current is None:
            ft.log(f"  還原檢查第 {attempt} 次:3014 讀不到,這次不寫")
            time.sleep(2)
            continue
        r = ft.try_cmd(key, f"&par={original}")
        ft.log(f"  還原 {key} par={original} 第 {attempt} 次 -> Status {ft.tag(r, 'Status') if r else '無回應'}")
        time.sleep(1)
    ft.log(f"!!! {key} 還原後仍無法確認是原值 {original} !!!")
    return False


def part_a(baseline):
    """回傳 3028 是否確認回到原值。"""
    original = baseline["3028"]
    try:
        live_switch(original)
    finally:
        time.sleep(1)
        ok = restore_value("3028", original)
    return ok


# ---------- B. 停錄後改設定 ----------

def stop_recording():
    r = ft.try_cmd("2001", "&par=0", timeout=ft.SLOW_TIMEOUT_S)
    ft.log(f"2001 par=0 -> Status {ft.tag(r, 'Status') if r else '無回應'}")
    time.sleep(STOP_SETTLE_S)
    samples = [ft.recording_seconds()]
    time.sleep(3)
    samples.append(ft.recording_seconds())
    flags = read_settings()
    stopped = flags.get("2016") == "0" and not ft.counter_advancing(samples)
    ft.log(f"停錄後:3014.2016={flags.get('2016')} 2016 秒數 {samples} → {'已停錄' if stopped else '看起來還在錄'}")
    return stopped


def try_one(key, name, allowed, original):
    """改一次再改回;回傳是否確認回到原值(沒改也算 True)。"""
    new_value = pick_new_value(original, allowed)
    if original not in allowed or new_value is None:
        ft.log(f"{key} {name}:原值 {original} 不在預期範圍 {allowed},不碰")
        return True
    try:
        r = ft.try_cmd(key, f"&par={new_value}")
        time.sleep(1)
        readback = read_settings().get(key)
        verdict = "停錄後可以改" if readback == new_value else "停錄後仍被忽略"
        ft.log(f"{key} {name}:{original} → par={new_value} -> Status {ft.tag(r, 'Status') if r else '無回應'};"
               f"讀回 {readback} → {verdict}")
    finally:
        restored = restore_value(key, original)
    return restored


def verify_all(keys, baseline):
    """還在停錄時,把改過的項目跟開始時再比一次;不同就寫回(現值讀不到不寫)。回傳還原不了的 [(key, 原值, 現值)]。"""
    if not keys:
        return []
    bad = []
    for attempt in range(1, VERIFY_ROUNDS + 1):
        now = read_settings()
        if not now:
            ft.log(f"  總檢查第 {attempt} 次:3014 讀不到,這次不寫")
            bad = [(k, baseline[k], None) for k in keys]
            time.sleep(2)
            continue
        bad = [(k, baseline[k], now.get(k)) for k in keys if now.get(k) != baseline[k]]
        if not bad:
            ft.log(f"  總檢查:{' '.join(keys)} 都是開始時的值")
            return []
        for key, original, current in bad:
            if current is None:
                ft.log(f"  總檢查:{key} 讀不到現值,不寫")
                continue
            r = ft.try_cmd(key, f"&par={original}")
            ft.log(f"  總檢查第 {attempt} 次:{key} 現在 {current},寫回 {original} -> Status {ft.tag(r, 'Status') if r else '無回應'}")
        time.sleep(1)
    final = read_settings()
    return [(k, baseline[k], final.get(k)) for k in keys if final.get(k) != baseline[k]]


def part_b(baseline):
    """回傳還原不了的 [(key, 原值, 現值)]。"""
    touched = []
    unresolved = []
    try:
        if not ft.step("停錄 2001 par=0", stop_recording):
            ft.log("沒有確認停錄,B 段不改任何設定")
            return []
        for key, name, allowed in TARGETS:
            if key not in baseline:
                ft.log(f"{key} {name}:3014 沒有這項,略過")
                continue
            touched.append(key)
            restored = ft.step(f"{key} {name}", lambda k=key, n=name, a=allowed: try_one(k, n, a, baseline[k]))
            if not restored:
                ft.log(f"!!! {key} 沒有確認改回原值,剩下的項目全部不做 !!!")
                break
        unresolved = ft.step("恢復錄影前總檢查(停錄中)", lambda: verify_all(touched, baseline))
        if unresolved is None:  # 總檢查本身出錯:當成全部不確定
            unresolved = [(k, baseline[k], None) for k in touched]
    finally:
        ft.step("恢復錄影", ft.ensure_recording)
    return unresolved


NAMES = dict((k, n) for k, n, _ in TARGETS) | {"3028": "即時畫面配置"}


def unresolved_banner(unresolved):
    if not unresolved:
        return []
    lines = ["", "!" * 40, "!!! 下面這些設定沒有改回開始時的值 !!!"]
    for key, original, current in unresolved:
        lines.append(f"!!! {key} {NAMES.get(key, '')}:開始時 {original},現在 {current if current is not None else '讀不到'}")
    lines.append("處理:打開原廠 App 把上面的項目改回「開始時」的值;改不了就截圖傳給 Claude。")
    lines.append("!" * 40)
    for line in lines:
        ft.log(line)
    return lines


def main():
    ft.OUT_DIR = f"rx5_settings2_{time.strftime('%Y%m%d_%H%M%S')}"
    os.makedirs(ft.OUT_DIR)
    banner = []
    print("提醒:跑完前讓 a-Shell 留在前景、螢幕不要鎖。約 2 分鐘,其中約 1 分鐘不錄影。", flush=True)
    try:
        ft.host = ft.ARGS[0] if ft.ARGS else ft.detect_host()
        ft.log(f"# RX5 settings test 2 (W7)  {time.strftime('%Y-%m-%d %H:%M:%S')}  writes={'ON' if ft.ALLOW_WRITES else 'off'}")
        if ft.host is None:
            ft.log("找不到記錄器:確認手機連上記錄器 WiFi")
            return
        state = {"8005": ft.try_cmd("8005") or "", "3037": ft.try_cmd("3037") or ""}
        baseline = read_settings()
        ft.save("before_3014.xml", ft.try_cmd("3014") or "")
        ft.log("開始時:" + " ".join(f"{k}={baseline.get(k)}" for k, _, _ in TARGETS)
               + f" 3028={baseline.get('3028')} 3037={ft.tag(state['3037'], 'Value')} 2016旗標={baseline.get('2016')}")
        for key, name, allowed in TARGETS:
            ft.log(f"  會試:{key} {name} {baseline.get(key)} → {pick_new_value(baseline.get(key), allowed)} → 改回")
        if not ft.ALLOW_WRITES:
            ft.log("沒帶 --writes,只做唯讀檢查")
            return
        if not ft.writes_allowed(state, baseline):
            ft.log("前置檢查沒過,不寫入")
            return
        unresolved = []
        ft.log("\n>>> A:串流中切 3028(錄影中)<<<")
        if not ft.step("A 串流中切 3028", lambda: part_a(baseline)):
            current = read_settings().get("3028")
            if current != baseline["3028"]:
                unresolved.append(("3028", baseline["3028"], current))
        if unresolved:
            ft.log("!!! 3028 沒有改回原值,B 段不做 !!!")
        else:
            ft.log("\n>>> B:停錄 → 逐項改再改回 → 總檢查 → 恢復錄影 <<<")
            unresolved += part_b(baseline)
        banner = ft.step("最後確認錄影狀態", lambda: ft.final_check(baseline)) or []
        banner += unresolved_banner(unresolved)
        ft.save("after_3014.xml", ft.try_cmd("3014") or "")
    finally:
        try:
            print(f"\n完成。把 {ft.make_zip()} 傳回 Mac。", flush=True)
        except Exception as exc:
            print(f"\n打包失敗({type(exc).__name__}: {exc}),請直接傳資料夾 {ft.OUT_DIR}", flush=True)
        for line in banner:
            print(line, flush=True)


if __name__ == "__main__":
    main()
