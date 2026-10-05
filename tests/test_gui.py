# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""The GtkAda GUI on an invisible display (tests/gui_driver.py), against
logicbridge-server --sim.

    python3 tests/test_gui.py [--shots DIR]     (make check-gui)

Uses the GUI as a user would, with the mouse and keyboard: captures,
sets a decoder, a name and a trigger in a channel's menu, searches the
decoded table, saves a PNG and a CSV, and closes; what it did must be in
the files saved and in the session kept, and come back when the GUI is
started again.  With --shots, saves screenshots there.
"""

import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gui_driver import Gui  # noqa: E402

SHOTS = None

# Where things are in a window of 1500 x 900
RUN = (27, 19)
REPEAT = (152, 19)
THRESHOLD = (740, 19)
FILE = (30, 60)
ALL_CHANNELS = (96, 61)
SEGMENTS = (1178, 19)
DISPLAY = (700, 300)
FILE_ITEM = {"vcd": 94, "png": 119, "csv": 144, "save setup": 170, "segments": 195,
             "load setup": 220, "about": 253}
# A label's menu: its entries, in order (chosen with the keys, as the menu
# opens upwards or downwards as it fits)
MENU = ["none", "rising", "falling", "high", "low", "stop", "name",
        "uart", "i2c", "spi", "i2s", "onewire", "can", "ws2812",
        # on a channel with a decoder
        "remove", "match", "no match"]


def row_y(row):
    """The middle of a row of the display, in the window: below the two
    rows of controls (84), the overview and the ruler (44); rows of 64"""
    return 84 + 44 + 64 * row + 32


class GuiTest(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.home = tempfile.mkdtemp()
        cls.g = Gui(home=cls.home)

    @classmethod
    def tearDownClass(cls):
        cls.g.close()

    def shot(self, name):
        if SHOTS:
            self.g.shot(os.path.join(SHOTS, name))

    def menu(self, row, entry, submenu=None):
        """Choose entry in a row's label menu (and in its submenu the
        entry after the first, submenu times)"""
        self.g.click(60, row_y(row), button=3)
        self.g.wait(0.4)
        self.g.key(*["Down"] * (MENU.index(entry) + 1))
        if submenu is not None:
            self.g.key("Right")
            self.g.wait(0.3)
            self.g.key(*["Down"] * submenu)
        self.g.key("Return")
        self.g.wait(0.6)

    def file_menu(self, entry, name):
        """Choose entry of the File menu and give the file dialog a name"""
        path = os.path.join(self.home, name)
        self.g.click(*FILE)
        self.g.wait(0.4)
        self.g.click(120, FILE_ITEM[entry])
        self.g.wait(1.0)
        self.g.key("ctrl+a")
        self.g.type(path)
        self.g.key("Return")
        self.g.wait(1.0)
        return path

    def session(self):
        with open(os.path.join(self.home, ".config/logicbridge/session.json")) as f:
            return json.load(f)

    # -- in order -------------------------------------------------------------

    def test_1_capture_and_decoder(self):
        g = self.g
        g.move(*DISPLAY)
        g.key("space")                       # run
        g.wait(1.5)
        self.menu(1, "uart")                 # D1: decode as UART ...
        g.key("Return")                      # the dialog's default: Decode
        g.wait(1.0)
        self.menu(1, "name")                 # D1: name ...
        g.type("TX")
        g.key("Return")
        g.wait(0.8)                          # the dialog closes
        self.menu(7, "falling")              # D7: trigger on its falling edge
        self.shot("gui-decoded.png")

    def test_2_find_and_save(self):
        g = self.g
        g.click(145, 685)                    # the Find field
        g.type("Logic")
        g.wait(0.8)
        self.shot("gui-find.png")
        csv = self.file_menu("csv", "found.csv")
        with open(csv) as f:
            lines = f.read().splitlines()
        self.assertEqual(lines[0].split(",")[:4],
                         ["time_s", "first_sample", "last_sample", "channel"])
        # "Logic" five letters, in each of the 32 messages captured
        self.assertEqual(len(lines) - 1, 5 * 32)
        self.assertEqual("".join(chr(int(line.split(",")[6])) for line in lines[1:6]), "Logic")
        self.assertIn('"TX"', lines[1])
        png = self.file_menu("png", "view.png")
        with open(png, "rb") as f:
            self.assertEqual(f.read(8), b"\x89PNG\r\n\x1a\n")
        self.assertGreater(os.path.getsize(png), 5000)

    def test_3_view_and_cursors(self):
        g = self.g
        g.move(*DISPLAY)
        g.drag(400, row_y(0), 440, row_y(0), button=3)     # zoom to 4 ms
        g.wait(0.6)
        g.click(500, row_y(0))                              # cursor A
        g.shift_click(900, row_y(0))                        # cursor B
        g.move(700, row_y(0))
        g.key("n")                                          # A to the next edge
        g.wait(0.6)
        self.shot("gui-cursors.png")

    def test_35_stop(self):
        g = self.g
        # D7 (chip select) already triggers on falling: stop where it rises
        self.menu(7, "stop", submenu=1)      # stop on rising edge
        g.move(*DISPLAY)
        g.key("space")
        g.wait(2.0)
        sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                        "../examples/arduino"))
        from check_gray import Server
        c = Server("127.0.0.1", g.port).hello["capture"]
        self.assertEqual(c["stop_on"], "7r")
        self.assertIsNotNone(c["stop_sample"])
        self.assertLess(c["samples"], 1_000_000)
        self.shot("gui-stop.png")

    def test_36_gate(self):
        g = self.g
        g.click(*SEGMENTS)                   # on: D7 falling to rising, again and again
        g.move(*DISPLAY)
        g.key("space")
        from check_gray import Server
        server = Server("127.0.0.1", g.port)
        for _ in range(40):
            g.wait(0.5)
            reply, _ = server.request("status")
            if not reply["busy"] and reply["capture"]["segments"]:
                break
        c = reply["capture"]
        self.assertGreater(c["segments"], 100)
        g.wait(1.0)
        g.key("Next")                        # PageDown: to one segment
        g.wait(0.8)
        self.shot("gui-gate.png")
        # The GUI has the segments: PageDown showed one, a few thousand samples
        with open(self.file_menu("save setup", "gate.json")) as f:
            view = json.load(f)["view"]
        with open(self.file_menu("segments", "segments.csv")) as f:
            lines = f.read().splitlines()
        self.assertEqual(lines[0].split(",")[:3], ["segment", "first_sample", "last_sample"])
        self.assertEqual(len(lines) - 1, c["segments"])
        self.assertLess(view["last"] - view["first"], 5000)
        g.click(*SEGMENTS)                   # off again

    def test_37_match(self):
        g = self.g
        self.menu(7, "stop", submenu=0)      # no stop for now: it would cut it short
        self.menu(1, "match")                # D1 (UART): trigger on decoded data ...
        g.wait(0.6)
        g.type("Logic")
        g.key("Return")
        g.wait(0.6)
        g.move(*DISPLAY)
        g.key("space")
        from check_gray import Server
        server = Server("127.0.0.1", g.port)
        for _ in range(30):
            g.wait(0.5)
            reply, _ = server.request("status")
            if not reply["busy"]:
                break
        c = reply["capture"]
        self.assertIsNotNone(c["trigger_sample"])
        reply, _ = server.request("decode", protocol="uart", ch=1, baud=115200)
        items = reply["items"]
        k = next(n for n, i in enumerate(items) if i["s"] == c["trigger_sample"])
        self.assertEqual(bytes(i["v"] for i in items[k:k + 5]), b"Logic")
        self.shot("gui-match.png")
        self.menu(1, "no match")
        self.menu(7, "stop", submenu=1)      # the stop back, on rising

    def test_4_settings(self):
        g = self.g
        g.click(*REPEAT)
        g.click(*ALL_CHANNELS)
        g.click(*THRESHOLD)
        g.key("ctrl+a")
        g.type("2,5")                        # the display's locale: a comma
        g.key("Tab")
        g.wait(0.5)
        self.shot("gui-settings.png")
        g.click(*REPEAT)                     # off again, before closing

    def test_45_about(self):
        g = self.g
        g.click(*FILE)
        g.wait(0.4)
        g.click(120, FILE_ITEM["about"])
        g.wait(2.5)
        self.assertTrue(g.xdo("search", "--name", "About LogicBridge"))
        self.shot("gui-about.png")
        g.key("Escape")
        g.wait(0.5)
        self.assertFalse(g.xdo("search", "--name", "About LogicBridge"))

    def test_5_session_is_kept(self):
        g = self.g
        g.key("ctrl+q")
        g.gui.wait(timeout=10)
        s = self.session()
        self.assertEqual(s["names"], {"1": "TX"})
        self.assertEqual(s["trigger"], "7f")
        self.assertEqual(s["stop_on"], "7r")
        self.assertEqual(s["all_channels"], True)
        self.assertEqual(s["repeat"], False)
        self.assertAlmostEqual(s["threshold"], 2.5, places=2)
        self.assertEqual([d["protocol"] for d in s["decoders"]], ["uart"])
        self.assertEqual(s["decoders"][0]["ch"], 1)
        self.assertLess(s["view"]["last"] - s["view"]["first"], 100_000)

        # Started again, it is all there, and the capture decoded
        g.start_gui()
        g.window_size(1500, 900)
        g.wait(1.5)
        self.shot("gui-restarted.png")
        g.key("ctrl+q")
        g.gui.wait(timeout=10)
        again = self.session()
        self.assertEqual(again["names"], {"1": "TX"})
        self.assertEqual(again["trigger"], "7f")
        self.assertEqual(again["decoders"], s["decoders"])
        g.start_gui()                        # for tearDown to close


if __name__ == "__main__":
    if "--shots" in sys.argv:
        i = sys.argv.index("--shots")
        SHOTS = sys.argv[i + 1]
        del sys.argv[i:i + 2]
    unittest.main(verbosity=1)
