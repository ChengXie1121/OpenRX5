"""RX5 唯讀探測(手機版):在 iPhone 的 a-Shell 用 `python3 rx5_phone_probe.py` 執行。

只送 PROTOCOL.md 6.0 / 6.1 列的唯讀請求,不送任何寫入指令(3001/3005/3006/3010 等)。
結果寫到同資料夾的 rx5_probe_out.txt,傳回 Mac 分析。
只用標準函式庫,方便在 a-Shell 跑。
"""

import socket
import sys
import time
import urllib.request

TIMEOUT_S = 6
# 兩個 App 依 gateway IP 選後端時出現過的位址(PROTOCOL.md 第 1、2 節)
CANDIDATE_HOSTS = ["192.168.1.254", "192.168.42.1", "192.168.100.1", "192.168.1.1"]
DETECT_TIMEOUT_S = 2
PORTS = [80, 554, 3333, 8192, 7878, 8787]

# (cmd, extra query, 用途) —— 全部唯讀;順序同 PROTOCOL.md 6.1
READ_ONLY_CMDS = [
    ("3016", "", "heartbeat"),
    ("3012", "", "韌體版本"),
    ("8005", "", "App 開場指紋"),
    ("3037", "", "目前工作模式"),
    ("3031", "&str=all", "完整設定選單"),
    ("3014", "", "全部設定目前值"),
    ("3024", "", "SD 卡狀態"),
    ("2016", "", "是否錄影中"),
    ("3017", "", "剩餘空間"),
    ("3019", "", "電量"),
    ("3015", "", "檔案列表"),
]


def port_open(host, port, timeout=TIMEOUT_S):
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def local_ip_towards(host):
    """手機往 host 走的那張網卡的 IP。UDP connect 只查路由,不會送出封包。"""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect((host, 80))
            return s.getsockname()[0]
    except OSError as exc:
        return f"unknown ({exc})"


def detect_host():
    for host in CANDIDATE_HOSTS:
        print(f"偵測 {host}:80 ...", flush=True)
        if port_open(host, 80, DETECT_TIMEOUT_S):
            return host
    return None


def get(url):
    started = time.monotonic()
    try:
        with urllib.request.urlopen(url, timeout=TIMEOUT_S) as resp:
            body = resp.read(200_000).decode("utf-8", errors="replace")
            return f"HTTP {resp.status} ({time.monotonic() - started:.1f}s)\n{body}"
    except Exception as exc:  # 要把每個失敗原因都記進輸出,不中斷其他請求
        return f"ERROR ({time.monotonic() - started:.1f}s): {type(exc).__name__}: {exc}"


def main():
    host = sys.argv[1] if len(sys.argv) > 1 else detect_host()
    lines = [f"# RX5 phone probe  {time.strftime('%Y-%m-%d %H:%M:%S')}", ""]
    lines.append("## 手機 IP(往各候選位址的路由)")
    for candidate in CANDIDATE_HOSTS:
        lines.append(f"{candidate}: local={local_ip_towards(candidate)}")
    lines.append("")
    if host is None:
        lines.append("候選 IP 的 port 80 都沒開:請看 iPhone 設定 Wi-Fi ⓘ 的「路由器」,用 python3 rx5_phone_probe.py <IP> 重跑")
        write_out(lines)
        return
    lines += [f"host={host}", "", "## TCP ports"]
    for port in PORTS:
        lines.append(f"{port}: {'open' if port_open(host, port) else 'closed'}")
    lines.append("")
    for cmd, extra, purpose in READ_ONLY_CMDS:
        url = f"http://{host}/?custom=1&cmd={cmd}{extra}"
        print(f"cmd={cmd} {purpose} ...", flush=True)
        lines += [f"## cmd={cmd}  {purpose}", url, get(url), ""]
    write_out(lines)


def write_out(lines):
    with open("rx5_probe_out.txt", "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
    print("\n完成,結果在 rx5_probe_out.txt")


if __name__ == "__main__":
    main()
