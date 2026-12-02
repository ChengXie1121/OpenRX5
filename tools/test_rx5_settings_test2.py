"""rx5_settings_test2.py 的安全機制測試:用假記錄器取代網路,不連任何裝置。

    cd tools && python3 -m unittest test_rx5_settings_test2 -v
"""

import re
import unittest
from unittest import mock

import rx5_field_test as ft
import rx5_settings_test2 as w7

BASELINE = {"2016": "1", "2001": "1", "3028": "2", "2003": "1", "2007": "1", "2004": "1",
            "2008": "1", "2012": "1", "2006": "0", "3007": "0"}


class FakeRecorder:
    """錄影中改設定會被忽略(PROTOCOL.md 實測),停錄後才生效。"""

    def __init__(self, stop_works=True, stuck=()):
        self.settings = dict(BASELINE)
        self.recording = True
        self.mode = "1"
        self.seconds = 10
        self.stop_works = stop_works
        self.stuck = set(stuck)  # 這些 key 第一次改了之後就再也改不回來
        self.changed_once = set()
        self.writes = []  # (cmd, par, recording)
        self.reads_after_first_write = []

    def cmd(self, number, extra=""):
        m = re.search(r"par=(\w+)", extra)
        par = m.group(1) if m else None
        if par is not None:
            self.writes.append((number, par, self.recording))
            if number == "2001":
                if par == "0" and self.stop_works:
                    self.recording = False
                elif par == "1":
                    self.recording, self.mode = True, "1"
            elif number == "3001":
                self.mode = "0" if par == "1" else self.mode
            elif number in self.settings:
                if number in self.stuck and number in self.changed_once:
                    pass
                elif not self.recording or number == "3028":
                    self.settings[number] = par
                    self.changed_once.add(number)
            return f"<Function><Cmd>{number}</Cmd><Status>0</Status></Function>"
        if self.writes:
            self.reads_after_first_write.append(number)
        if number == "3014":
            values = dict(self.settings, **{"2016": "1" if self.recording else "0"})
            return "<Function>" + "".join(f"<Cmd>{k}</Cmd><Status>{v}</Status>" for k, v in values.items()) + "</Function>"
        if number == "3037":
            return f"<Function><Cmd>3037</Cmd><Status>0</Status><Value>{self.mode if self.recording else '0'}</Value></Function>"
        if number == "2016":
            if self.recording:
                self.seconds += 3
            return f"<Function><Cmd>2016</Cmd><Status>0</Status><Value>{self.seconds if self.recording else 0}</Value></Function>"
        return None

    def setting_writes(self):
        return [w for w in self.writes if w[0] not in ("2001", "3001")]

    def index_of_resume(self):
        return next(i for i, w in enumerate(self.writes) if w[:2] == ("2001", "1"))


class W7SafetyTests(unittest.TestCase):
    def run_b(self, recorder):
        patches = [
            mock.patch.object(ft, "try_cmd", side_effect=lambda n, e="", timeout=0: recorder.cmd(n, e)),
            mock.patch.object(ft, "OUT_DIR", ""),
            mock.patch("time.sleep", lambda s: None),
            mock.patch("builtins.print", lambda *a, **k: None),
        ]
        for p in patches:
            p.start()
        self.addCleanup(lambda: [p.stop() for p in patches])
        return w7.part_b(dict(BASELINE))

    def test_unconfirmed_stop_writes_no_setting(self):
        recorder = FakeRecorder(stop_works=False)
        unresolved = self.run_b(recorder)
        self.assertEqual(recorder.setting_writes(), [])
        self.assertEqual(unresolved, [])
        self.assertEqual(recorder.writes[0], ("2001", "0", True))
        self.assertGreater(recorder.reads_after_first_write.count("3037"), 0, "the resume step ran")

    def test_happy_path_changes_each_target_once_and_restores_before_resume(self):
        recorder = FakeRecorder()
        unresolved = self.run_b(recorder)
        self.assertEqual(unresolved, [])
        self.assertEqual(recorder.settings, BASELINE)
        resume = recorder.index_of_resume()
        changed = [w for w in recorder.writes[:resume] if w[0] not in ("2001", "3001")]
        # 每項:改一次 + 改回一次,全部在停錄中、恢復錄影之前
        self.assertEqual(changed, [
            ("2003", "2", False), ("2003", "1", False), ("2007", "0", False), ("2007", "1", False),
            ("2004", "0", False), ("2004", "1", False), ("2008", "0", False), ("2008", "1", False),
            ("2012", "0", False), ("2012", "1", False), ("2006", "1", False), ("2006", "0", False),
            ("3007", "3", False), ("3007", "0", False)])
        self.assertEqual([w for w in recorder.writes[resume:] if w[0] not in ("2001", "3001")], [])

    def test_failed_restore_stops_remaining_items_and_reports_before_resume(self):
        recorder = FakeRecorder(stuck={"2003"})  # 第一項改得了、改不回
        unresolved = self.run_b(recorder)
        touched = {w[0] for w in recorder.setting_writes()}
        self.assertEqual(touched, {"2003"}, "the items after the stuck one are never written")
        resume = recorder.index_of_resume()
        rewrites = [i for i, w in enumerate(recorder.writes) if w[:2] == ("2003", "1")]
        self.assertGreater(len(rewrites), w7.RESTORE_ATTEMPTS, "the pre-resume check rewrote it again")
        self.assertTrue(all(i < resume for i in rewrites), "every rewrite happens while stopped")
        self.assertEqual(unresolved, [("2003", "1", "2")])
        with mock.patch.object(ft, "OUT_DIR", ""), mock.patch("builtins.print", lambda *a, **k: None):
            banner = w7.unresolved_banner(unresolved)
        self.assertTrue(any("2003" in line and "開始時 1" in line and "現在 2" in line for line in banner))
        self.assertTrue(recorder.recording)


class W7PartAGateTests(unittest.TestCase):
    def test_unrestored_3028_skips_part_b(self):
        recorder = FakeRecorder(stuck={"3028"})
        with mock.patch.object(ft, "try_cmd", side_effect=lambda n, e="", timeout=0: recorder.cmd(n, e)), \
                mock.patch.object(ft, "detect_host", return_value="127.0.0.1"), \
                mock.patch.object(ft, "ALLOW_WRITES", True), mock.patch.object(ft, "ARGS", []), \
                mock.patch.object(w7, "live_switch", lambda original: recorder.cmd("3028", "&par=0")), \
                mock.patch.object(ft, "writes_allowed", return_value=True), \
                mock.patch.object(ft, "final_check", return_value=[]), \
                mock.patch.object(ft, "make_zip", return_value="x.zip"), \
                mock.patch.object(ft, "save", lambda *a: None), mock.patch("os.makedirs", lambda *a, **k: None), \
                mock.patch.object(ft, "log", lambda *a: None), mock.patch("time.sleep", lambda s: None), \
                mock.patch("builtins.print", lambda *a, **k: None):
            w7.main()
        self.assertEqual({w[0] for w in recorder.writes}, {"3028"}, "no stop and no setting writes after 3028 stuck")


if __name__ == "__main__":
    unittest.main()
