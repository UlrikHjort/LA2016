# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""The browser client in a real browser: headless Firefox, driven through
Marionette, against logicbridge-server --sim --web.

    python3 tests/test_web.py [--shots DIR]     (make check-web)

Uses the page as a user would, through its own events: runs a capture,
sets decoders in the channel menus and their dialogs, zooms, places
cursors, and saves a setup.  With --shots, saves screenshots there.
"""

import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tests"))
from marionette import Firefox  # noqa: E402

SERVER = os.path.join(ROOT, "bin", "logicbridge-server")
SHOTS = None


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class WebTest(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.web = free_port()
        cls.server = subprocess.Popen(
            [SERVER, "--sim", "--port", str(free_port()), "--web", str(cls.web)],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.5)
        cls.downloads = tempfile.mkdtemp()
        cls.ff = Firefox(width=1400, height=900, port=free_port(),
                         downloads=cls.downloads)
        cls.ff.go("http://127.0.0.1:%d/" % cls.web)
        cls.wait_for(cls, lambda: "connected" == cls.text(cls, "connection"))

    @classmethod
    def tearDownClass(cls):
        cls.ff.close()
        cls.server.terminate()
        cls.server.wait()

    def text(self, id):
        return self.ff.js("return document.getElementById(arguments[0]).textContent", id)

    def wait_for(self, condition, timeout=15):
        end = time.time() + timeout
        while time.time() < end:
            if condition():
                return
            time.sleep(0.1)
        raise AssertionError("timed out; status: %r" % self.text("status"))

    def shot(self, name):
        if SHOTS:
            self.ff.shot(os.path.join(SHOTS, name))

    # The page's own events, at points of the canvas
    def mouse(self, kind, x, y, button=0, shift=False):
        self.ff.js("""
            const c = document.getElementById('wave'), r = c.getBoundingClientRect();
            const [kind, x, y, button, shift] = arguments;
            const target = kind === 'mouseup' ? window : c;
            target.dispatchEvent(new MouseEvent(kind, {clientX: r.left + x,
              clientY: r.top + y, button, shiftKey: shift, bubbles: true}));""",
                   kind, x, y, button, shift)

    def click(self, x, y, shift=False):
        self.mouse("mousedown", x, y, 0, shift)
        self.mouse("mouseup", x, y, 0, shift)

    def row_y(self, ch):
        """The middle of channel ch's row (rows only for the channels in use)"""
        return self.ff.js("""const w = window.logicbridge.wave;
            return w.rowY(arguments[0]) + w.rowHeight / 2;""", ch)

    def menu(self, ch, entry):
        """Choose entry (the start of its text) in channel ch's label menu"""
        self.mouse("mousedown", 40, self.row_y(ch), button=2)
        found = self.ff.js("""
            for (const d of document.querySelectorAll('#menu div'))
              if (d.textContent.replace(/^[●\\s]+/, '').startsWith(arguments[0])) {
                d.click(); return true; }
            return false;""", entry)
        self.assertTrue(found, "no menu entry %s in %r" % (entry, self.ff.js(
            "return [...document.querySelectorAll('#menu div')].map(d => d.textContent)")))

    def dialog(self, fields):
        """Fill the decoder dialog and press Decode"""
        self.ff.js("""
            const f = arguments[0];
            for (const [name, value] of Object.entries(f)) {
              const el = document.querySelector('#decoder-fields [name=' + name + ']');
              if (el.type === 'checkbox') el.checked = value; else el.value = value;
            }
            document.querySelector('#decoder-dialog button[value=ok]').click();""",
                   fields)

    # -- the tests, in order --------------------------------------------------

    def test_1_hello(self):
        self.assertIn("simulated", self.text("title"))
        self.assertIn("LA2016", self.text("status"))

    def test_2_capture(self):
        # D0 .. D11: the simulator's signals; D8 .. D11 are off by default
        # and have rows only with "All channels"
        show_all = """const e = document.getElementById('all-channels'); e.checked = arguments[0];
                      e.dispatchEvent(new Event('change'))"""
        self.ff.js(show_all, True)
        for ch in (8, 9, 10, 11):
            self.click(40, self.row_y(ch))
        self.ff.js(show_all, False)
        self.assertEqual(self.ff.js("return window.logicbridge.wave.rows.length"), 12)
        self.ff.js("document.getElementById('run').click()")
        self.wait_for(lambda: self.text("status").startswith("Captured"))
        self.assertIn("1000000 samples at 10.0 MHz", self.text("status"))
        self.shot("web-capture.png")

    def test_3_decoders(self):
        self.menu(1, "Decode as UART")
        self.dialog({"baud": 115200})
        self.wait_for(lambda: "D1 UART:" in self.text("status"))
        self.menu(3, "Decode as I2C")
        self.dialog({"scl": 2})
        self.wait_for(lambda: "D3 I2C:" in self.text("status"))
        self.menu(5, "Decode as SPI")
        self.dialog({"role": "MOSI", "clk": 4, "cs": 7})
        self.wait_for(lambda: "D5 SPI MOSI:" in self.text("status"))
        self.menu(11, "Decode as I2S")
        self.dialog({"bclk": 9, "ws": 10})
        self.wait_for(lambda: "D11 I2S:" in self.text("status"))
        # A new capture decodes with all four
        self.ff.js("document.getElementById('run').click()")
        self.wait_for(lambda: all(t in self.text("status") for t in
                                  ("D1 UART", "D3 I2C", "D5 SPI MOSI", "D11 I2S")))

    def test_4_trigger(self):
        self.menu(7, "Trigger on falling edge")
        self.ff.js("document.getElementById('run').click()")
        self.wait_for(lambda: "triggered" in self.text("status")
                      or "D1 UART" in self.text("status"))
        self.wait_for(lambda: "D11 I2S" in self.text("status"))

    def test_5_zoom_and_cursors(self):
        w = self.ff.js("return document.getElementById('wave').clientWidth")
        x = 142 + (w - 150) * 0.1       # near the trigger, at 10 %
        for _ in range(28):
            self.ff.js("""
                const c = document.getElementById('wave'), r = c.getBoundingClientRect();
                c.dispatchEvent(new WheelEvent('wheel', {clientX: r.left + arguments[0],
                  clientY: r.top + 100, deltaY: -100, bubbles: true, cancelable: true}));""", x)
        time.sleep(0.8)
        self.click(x - 100, self.row_y(0))
        self.click(x + 100, self.row_y(0), shift=True)
        time.sleep(0.5)
        footer = self.text("footer")
        self.assertIn("A ", footer)
        self.assertIn("B-A", footer)
        # Pointing at D8 (10 kHz, 25 % high): its pulse
        self.mouse("mousemove", x + 50, self.row_y(8))
        self.wait_for(lambda: "D8 " in self.text("footer"))
        self.assertRegex(self.text("footer"), r"period 100 µs \(10\.0 kHz\), high 25 %")
        self.shot("web-decoded.png")

    def key(self, key):
        self.ff.js("""document.getElementById('wave').dispatchEvent(
            new KeyboardEvent('keydown', {key: arguments[0], bubbles: true, cancelable: true}))""", key)
        time.sleep(0.3)

    def view(self):
        """The samples in view, counted from the trigger"""
        return self.ff.js("""const w = window.logicbridge.wave, [first, last] = w.viewRange();
            const t = w.capture.trigger_sample || 0;
            return {first: first - t, last: last - t};""")

    def test_6_keys(self):
        self.key("f")
        whole = self.view()
        self.assertEqual(whole["last"] - whole["first"], 1_000_000)
        for _ in range(4):
            self.key("+")                    # zooms around the pointer
        self.key("t")                        # then to the trigger
        zoomed = self.view()
        self.assertEqual(zoomed["last"] - zoomed["first"], 62_500)
        self.assertLess(abs(zoomed["first"] + zoomed["last"]), 1000, "around the trigger")
        self.key("ArrowRight")
        self.assertEqual(self.view()["first"] - zoomed["first"], 12_500)
        # Cursor A from edge to edge of D8: 25 us high, 75 us low
        self.mouse("mousemove", 600, self.row_y(8))
        self.key("Escape")
        self.key("n")
        first = self.text("footer")
        self.key("n")
        self.key("n")
        self.assertNotEqual(self.text("footer"), first)
        self.assertRegex(self.text("footer"), r"^A -?[0-9.]+ (ms|µs)")

    def test_7_table_and_names(self):
        rows = lambda: self.ff.js("return document.querySelectorAll('#decoded-rows tr').length")
        self.assertGreater(rows(), 1000)
        self.ff.js("""const f = document.getElementById('find'); f.value = arguments[0];
                      f.dispatchEvent(new Event('input'))""", "LogicBridge")
        self.wait_for(lambda: " of " in self.text("decoded-count"))
        found = rows()
        self.assertEqual(found % 11, 0)      # whole words of 11 letters
        self.assertGreater(found, 100)
        self.assertEqual(self.ff.js("""return [...document.querySelectorAll('#decoded-rows tr')]
            .slice(0, 11).map((r) => r.cells[4].textContent).join('')"""), "LogicBridge")
        # A row shows its item; a name shows in the table
        self.ff.js("document.querySelector('#decoded-rows tr').click()")
        self.assertIn("A ", self.text("footer"))
        self.menu(1, "Name")
        self.ff.js("""document.getElementById('name-input').value = 'TX';
                      document.querySelector('#name-dialog button[value=ok]').click()""")
        self.wait_for(lambda: self.ff.js(
            "return document.querySelector('#decoded-rows tr').cells[1].textContent") == "TX")

    def file_menu(self, entry):
        self.ff.js("document.getElementById('file').click()")
        found = self.ff.js("""
            for (const d of document.querySelectorAll('#menu div'))
              if (d.textContent.trim().startsWith(arguments[0])) { d.click(); return true; }
            return false;""", entry)
        self.assertTrue(found, "no File entry " + entry)

    def downloaded(self, name):
        path = os.path.join(self.downloads, name)
        self.wait_for(lambda: os.path.exists(path) and os.path.getsize(path) > 0)
        return path

    def test_8_files(self):
        self.file_menu("Save setup")
        with open(self.downloaded("setup.json"), encoding="utf-8") as f:
            setup = json.load(f)
        self.assertEqual(setup["trigger"], "7f")
        self.assertEqual(setup["view"]["relative"], "trigger")
        self.assertEqual(setup["names"], {"1": "TX"})
        self.assertEqual(sorted(d["protocol"] for d in setup["decoders"]),
                         ["i2c", "i2s", "spi", "uart"])
        self.file_menu("Save decoded data as CSV")
        with open(self.downloaded("decoded.csv"), encoding="utf-8") as f:
            lines = f.read().splitlines()
        self.assertEqual(lines[0], "time_s,first_sample,last_sample,channel,type,value_hex,value,text")
        self.assertEqual("".join(chr(int(line.split(",")[6])) for line in lines[1:12]),
                         "LogicBridge")
        self.assertIn('"TX"', lines[1])
        self.file_menu("Save the display as PNG")
        with open(self.downloaded("capture.png"), "rb") as f:
            self.assertEqual(f.read(8), b"\x89PNG\r\n\x1a\n")

    def test_9_settings_and_session(self):
        value = lambda id: self.ff.js("return document.getElementById(arguments[0]).value", id)
        change = """const e = document.getElementById(arguments[0]);
                    if (e.type === 'checkbox') e.checked = arguments[1]; else e.value = arguments[1];
                    e.dispatchEvent(new Event('change'))"""
        self.ff.js(change, "threshold", "2.5")
        self.assertEqual(self.ff.js(
            "const l = document.getElementById('logic'); return l.options[l.selectedIndex].text"),
            "5 V CMOS")
        self.ff.js(change, "logic", "0.9")
        self.assertEqual(value("threshold"), "0.9")
        self.ff.js(change, "all-channels", True)
        # The session is kept in the browser: reload, and it is all there
        self.ff.go("http://127.0.0.1:%d/" % self.web)
        self.wait_for(lambda: "connected" == self.text("connection"))
        self.wait_for(lambda: "D11 I2S" in self.text("status"))
        self.assertEqual(value("threshold"), "0.9")
        self.assertTrue(self.ff.js("return document.getElementById('all-channels').checked"))
        self.wait_for(lambda: self.ff.js("""return [...document.querySelectorAll('#decoded-rows tr')]
            .some((r) => r.cells[1].textContent === 'TX')"""))
        self.assertEqual(self.ff.js("return window.logicbridge.wave.names[1]"), "TX")
        self.shot("web-restarted.png")

    def test_a_repeat(self):
        ids = []
        capture = lambda: self.text("status")
        self.ff.js("""document.getElementById('repeat').checked = true;
                      document.getElementById('run').click()""")
        time.sleep(2.5)
        self.assertTrue(self.ff.js("return document.getElementById('run').disabled"))
        self.ff.js("document.getElementById('stop').click()")
        self.wait_for(lambda: not self.ff.js("return document.getElementById('run').disabled"))
        self.ff.js("document.getElementById('repeat').checked = false")


    def test_b_about(self):
        self.file_menu("About")
        self.assertTrue(self.ff.js("return document.getElementById('about').open"))
        self.assertEqual(self.text("about-version"), "Version 0.1.0")
        time.sleep(9)        # until the first letters are decoded
        lit = self.ff.js("""
            const c = document.getElementById('about-screen');
            const d = c.getContext('2d').getImageData(0, 0, c.width, c.height).data;
            let n = 0;
            for (let i = 0; i < d.length; i += 4) if (d[i] + d[i + 1] + d[i + 2] > 300) n++;
            return n;""")
        self.assertGreater(lit, 1000)
        self.shot("web-about.png")
        self.ff.js("document.getElementById('about-close').click()")
        self.assertFalse(self.ff.js("return document.getElementById('about').open"))


    def test_c_stop(self):
        self.ff.js("window.logicbridge.wave.setTrigger('')")
        self.menu(7, "Trigger on falling edge")
        self.menu(7, "Stop the capture")
        self.ff.js("""
            for (const d of document.querySelectorAll('#menu div'))
              if (d.textContent.trim() === 'Stop on rising edge') d.click();""")
        self.assertEqual(self.ff.js("return window.logicbridge.wave.stopOn()"), "7r")
        self.ff.js("document.getElementById('run').click()")
        self.wait_for(lambda: "stopped" in self.text("status"))
        c = self.ff.js("return window.logicbridge.wave.capture")
        self.assertIsNotNone(c["stop_sample"])
        self.assertLess(c["samples"], 1_000_000)
        self.shot("web-stop.png")
        self.menu(7, "Stop the capture")
        self.ff.js("""
            for (const d of document.querySelectorAll('#menu div'))
              if (d.textContent.trim().startsWith('Do not stop')) d.click();""")
        self.assertEqual(self.ff.js("return window.logicbridge.wave.stopOn()"), "")


    def test_d_gate(self):
        w = "window.logicbridge.wave"
        self.ff.js(w + ".setTrigger('7f'); " + w + ".setStopOn('7r')")
        self.ff.js("""const s = document.getElementById('samples');
            s.value = '100000'; s.dispatchEvent(new Event('change'));
            document.getElementById('gate').checked = true;
            document.getElementById('run').click()""")
        self.wait_for(lambda: "segments, over" in self.text("status"))
        self.wait_for(lambda: self.ff.js("return %s.segs.length" % w) > 0)
        n = self.ff.js("return %s.capture.segments" % w)
        self.assertGreater(n, 30)            # 2325 samples each, with the margins
        self.assertEqual(self.ff.js("return %s.segs.length" % w), n)
        # One SPI transfer every millisecond
        t = self.ff.js("return %s.segs.slice(0, 3).map(g => g.t)" % w)
        self.assertAlmostEqual(t[2] - t[1], 1e-3, places=7)
        self.shot("web-gate.png")
        # The table of segments, and as CSV
        rows = self.ff.js("return [...document.querySelectorAll('#segments-rows tr')].length")
        self.assertEqual(rows, n)
        self.file_menu("Save segments as CSV")
        with open(self.downloaded("segments.csv"), encoding="utf-8") as f:
            lines = f.read().splitlines()
        self.assertEqual(lines[0], "segment,first_sample,last_sample,start_sample,stop_sample,"
                                   "start_s,length_s,gap_s")
        self.assertEqual(len(lines), n + 1)
        second = lines[2].split(",")
        self.assertAlmostEqual(float(second[5]) - float(lines[1].split(",")[5]), 1e-3, places=6)
        self.assertAlmostEqual(float(second[6]), 32.4e-6, places=7)     # CS low
        here = "return %s.segAt(%s.first + %s.span / 2)" % (w, w, w)
        self.key("PageDown")                 # to one segment
        j = self.ff.js(here)
        size = self.ff.js("return %s.segEnd(%d) - %s.segs[%d].first" % (w, j, w, j))
        self.assertAlmostEqual(self.ff.js("return %s.span" % w), size * 1.1, delta=2)
        self.key("PageDown")
        self.assertEqual(self.ff.js(here), j + 1)
        self.key("PageUp")
        self.assertEqual(self.ff.js(here), j)
        self.ff.js("document.getElementById('gate').checked = false; " + w + ".setStopOn('')")


    def test_e_match_and_new_decoders(self):
        w = "window.logicbridge.wave"
        self.ff.js("document.getElementById('gate').checked = false; " + w + ".setTrigger('')")
        # 1-Wire, CAN and WS2812 on the simulator's D12 .. D14, by the menus
        self.ff.js("const a = document.getElementById('all-channels'); if (!a.checked) a.click()")
        self.menu(12, "Decode as 1-Wire")
        self.dialog({})
        self.menu(13, "Decode as CAN")
        self.dialog({"bitrate": "250000"})
        self.menu(14, "Decode as WS2812")
        self.dialog({})
        # And a trigger on decoded data: where the CAN says CA FE
        self.menu(13, "Trigger on decoded data")
        self.ff.js("""document.getElementById('match-input').value = 'CA FE';
            document.getElementById('match-hex').value = '1';
            document.querySelector('#match-dialog button[value=ok]').click()""")
        before = self.ff.js("return %s.capture ? %s.capture.id : 0" % (w, w))
        self.ff.js("""const s = document.getElementById('samples');
            s.value = '1000000'; s.dispatchEvent(new Event('change'));
            document.getElementById('run').click()""")
        # The new capture, and its decoded items
        self.wait_for(lambda: self.ff.js(
            "return %s.capture && %s.capture.id > arguments[0] && %s.decoded.some(d => d.light)"
            % (w, w, w), before))
        c = self.ff.js("return %s.capture" % w)
        self.assertIsNotNone(c["trigger_sample"])
        kinds = self.ff.js("return %s.decoded.filter(d => d.ch === 13).map(d => d.label)" % w)
        self.assertIn("ID 123", kinds)
        self.assertIn("ID 01ABCDEF", kinds)
        leds = self.ff.js("return %s.decoded.filter(d => d.light).map(d => d.label)" % w)
        self.assertEqual(leds[:4], ["#FF0000", "#00FF00", "#0000FF", "#123456"])
        resets = self.ff.js("return %s.decoded.filter(d => d.ch === 12 && d.label === 'RESET').length" % w)
        self.assertGreater(resets, 0)
        # The trigger sits on the CA
        at = self.ff.js("return %s.decoded.filter(d => d.ch === 13 && d.s === %s.capture.trigger_sample).map(d => d.label)"
                        % (w, w))
        self.assertEqual(at, ["CA"])
        self.shot("web-protocols.png")


if __name__ == "__main__":
    if "--shots" in sys.argv:
        i = sys.argv.index("--shots")
        SHOTS = sys.argv[i + 1]
        del sys.argv[i:i + 2]
    unittest.main(verbosity=1)
