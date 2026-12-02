"""RX5 停錄後改設定測試(W6,2026-11-16 Cheng 核准)。

問題:錄影中改 2011 / 2003 會回 Status 0 但被忽略。這支測「先停錄再改」會不會生效。
核准範圍只有:2001 par=0 停錄 → 2011 改成另一個值一次 → 讀回 → 改回原值 → 2001 par=1 開錄。
不碰 2003 或其他設定。

用法(iPhone a-Shell,和 rx5_field_test.py 放同一個資料夾,機車停好、電源開著):
    python3 rx5_settings_test.py --writes
沒帶 --writes 只做唯讀檢查。結果打包成 rx5_settings_<時間>.zip。
"""

import os
import time

import rx5_field_test as ft

TARGET = "2011"
STOP_SETTLE_S = 3
RESTORE_ATTEMPTS = 5


def read_settings():
    return ft.settings_map(ft.try_cmd("3014") or "")


def stop_recording():
    r = ft.try_cmd("2001", "&par=0", timeout=ft.SLOW_TIMEOUT_S)
    ft.log(f"2001 par=0 -> Status {ft.tag(r, 'Status') if r else '無回應'}")
    time.sleep(STOP_SETTLE_S)
    samples = [ft.recording_seconds()]
    time.sleep(3)
    samples.append(ft.recording_seconds())
    flags = read_settings()
    mode = ft.tag(ft.try_cmd("3037") or "", "Value")
    stopped = flags.get("2016") == "0" and not ft.counter_advancing(samples)
    ft.log(f"停錄後:3037={mode} 3014.2016={flags.get('2016')} 2016 秒數 {samples} → {'已停錄' if stopped else '看起來還在錄'}")
    return stopped


def change_and_restore(original):
    new_value = "1" if original != "1" else "0"
    try:
        r = ft.try_cmd(TARGET, f"&par={new_value}")
        time.sleep(1)
        readback = read_settings().get(TARGET)
        ft.log(f"{TARGET} par={new_value} -> Status {ft.tag(r, 'Status') if r else '無回應'};讀回 {readback}"
               f" → {'停錄後可以改' if readback == new_value else '停錄後仍被忽略'}")
    finally:
        restore(original)


def restore(original):
    for attempt in range(1, RESTORE_ATTEMPTS + 1):
        current = read_settings().get(TARGET)
        if current == original:
            ft.log(f"{TARGET} 已是原值 {original}")
            return True
        if current is None:  # 不知道現值就不寫,下一輪再讀
            ft.log(f"還原檢查第 {attempt} 次:3014 讀不到,這次不寫")
            time.sleep(2)
            continue
        r = ft.try_cmd(TARGET, f"&par={original}")
        ft.log(f"還原 {TARGET} par={original} 第 {attempt} 次 -> Status {ft.tag(r, 'Status') if r else '無回應'}")
        time.sleep(1)
    ft.log(f"!!! {TARGET} 還原後仍無法確認是原值 {original} !!!")
    return False


def main():
    ft.OUT_DIR = f"rx5_settings_{time.strftime('%Y%m%d_%H%M%S')}"
    os.makedirs(ft.OUT_DIR)
    banner = []
    print("提醒:跑完前讓 a-Shell 留在前景、螢幕不要鎖。約 30 秒不錄影。", flush=True)
    try:
        ft.host = ft.ARGS[0] if ft.ARGS else ft.detect_host()
        ft.log(f"# RX5 settings test  {time.strftime('%Y-%m-%d %H:%M:%S')}  writes={'ON' if ft.ALLOW_WRITES else 'off'}")
        if ft.host is None:
            ft.log("找不到記錄器:確認手機連上記錄器 WiFi")
            return
        state = {"8005": ft.try_cmd("8005") or "", "3037": ft.try_cmd("3037") or ""}
        baseline = read_settings()
        ft.save("before_3014.xml", ft.try_cmd("3014") or "")
        ft.log(f"開始時 {TARGET}={baseline.get(TARGET)} 3037={ft.tag(state['3037'], 'Value')} 2016旗標={baseline.get('2016')}")
        if not ft.ALLOW_WRITES:
            ft.log("沒帶 --writes,只做唯讀檢查")
            return
        if not ft.writes_allowed(state, baseline) or TARGET not in baseline:
            ft.log("前置檢查沒過,不寫入")
            return
        ft.log("\n>>> W6 開始:停錄 → 改 2011 → 改回 → 開錄 <<<")
        try:
            ft.step("停錄 2001 par=0", stop_recording)
            ft.step(f"改 {TARGET} 再改回", lambda: change_and_restore(baseline[TARGET]))
        finally:
            ft.step("恢復錄影", ft.ensure_recording)
        banner = ft.step("最後確認錄影狀態", lambda: ft.final_check(baseline)) or []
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
