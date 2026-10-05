# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Protocol tests for logicbridge-server, run against its simulated analyzer.

    python3 tests/test_server.py            (make check-server)

Starts bin/logicbridge-server --sim on a free port and checks the requests
and events of docs/PROTOCOL.md against the known simulated signals (see
src/kingst-simulator.ads).
"""

import json
import os
import socket
import struct
import subprocess
import tempfile
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SERVER = os.path.join(ROOT, "bin", "logicbridge-server")


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Client:
    """A minimal protocol client: requests, replies, and the events between."""

    def __init__(self, port):
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=30)
        self.file = self.sock.makefile("rb")
        self.events = []
        self.next_id = 1
        self.hello, _ = self.receive()

    def receive(self):
        message = json.loads(self.file.readline())
        payload = self.file.read(message["bytes"]) if "bytes" in message else b""
        return message, payload

    def send(self, cmd, **members):
        members.update(cmd=cmd, id=self.next_id)
        self.next_id += 1
        self.sock.sendall((json.dumps(members) + "\n").encode())
        return members["id"]

    def reply(self, request_id):
        while True:
            message, payload = self.receive()
            if "event" in message:
                self.events.append(message)
            elif message["id"] == request_id:
                return message, payload

    def request(self, cmd, **members):
        return self.reply(self.send(cmd, **members))

    def close(self):
        self.file.close()
        self.sock.close()


class ServerTest(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.port = free_port()
        cls.server = subprocess.Popen(
            [SERVER, "--sim", "--port", str(cls.port)],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(50):
            try:
                cls.client = Client(cls.port)
                break
            except OSError:
                time.sleep(0.1)
        else:
            raise RuntimeError("the server did not start")
        # One capture of the simulated signals, for most tests
        cls.info, _ = cls.client.request(
            "capture", rate=10e6, samples=200_000, channels=0xFFF)

    @classmethod
    def tearDownClass(cls):
        cls.client.close()
        cls.client.file.close()
        cls.server.terminate()
        cls.server.wait()

    def ok(self, cmd, **members):
        reply, payload = self.client.request(cmd, **members)
        self.assertTrue(reply["ok"], reply.get("error"))
        return reply, payload

    def fails(self, cmd, text, **members):
        reply, _ = self.client.request(cmd, **members)
        self.assertFalse(reply["ok"])
        self.assertIn(text, reply["error"])

    # -- connection -------------------------------------------------------

    def test_hello(self):
        hello = Client(self.port).hello
        self.assertEqual(hello["event"], "hello")
        self.assertEqual(hello["protocol"], 1)
        self.assertEqual(hello["source"], "sim")
        self.assertEqual(hello["model"]["name"], "LA2016")
        self.assertEqual(hello["model"]["max_rate"], 200_000_000)

    def test_status(self):
        reply, _ = self.ok("status")
        self.assertEqual(reply["busy"], "")
        self.assertEqual(reply["capture"]["samples"], 200_000)

    def test_errors(self):
        self.fails("bogus", "unknown cmd")
        self.fails("capture", "trigger", trigger="0r,1f")
        self.fails("capture", "rate", rate=1e9)
        self.fails("capture", "channels", channels=0)
        self.fails("measure", "ch", ch=16)
        self.fails("view", "first", first=5, last=5, width=10)
        self.fails("decode", "protocol", protocol="lin")
        self.fails("pwm", "ch", ch=3, on=True)
        self.sock_raw('{"cmd": "status"')   # not JSON: still an answer

    def sock_raw(self, line):
        self.client.sock.sendall((line + "\n").encode())
        reply, _ = self.client.receive()
        while "event" in reply:
            reply, _ = self.client.receive()
        self.assertFalse(reply["ok"])

    # -- capturing --------------------------------------------------------

    def test_capture_events(self):
        other = Client(self.port)
        reply, _ = self.ok("capture", rate=1e6, samples=10_000, channels=3)
        self.assertEqual(reply["capture"]["rate"], 1_000_000)
        self.assertIsNone(reply["capture"]["trigger_sample"])
        # Every client hears of it, the one that asked too
        names = [e["event"] for e in other_events(other, 2)]
        self.assertEqual(names, ["capturing", "capture"])
        other.close()
        # Put the shared capture back as the other tests expect it
        type(self).info, _ = self.client.request(
            "capture", rate=10e6, samples=200_000, channels=0xFFF)

    def test_trigger(self):
        reply, _ = self.ok("capture", rate=10e6, samples=100_000,
                           channels=0xFF, trigger="7f", pre=20)
        capture = reply["capture"]
        self.assertEqual(capture["trigger"], "7f")
        self.assertEqual(capture["trigger_sample"], 20_000)
        _, data = self.ok("samples", first=19_999, last=20_001)
        before, after = struct.unpack("<HH", data)
        self.assertTrue(before & 0x80 and not after & 0x80, "D7 falls")
        type(self).info, _ = self.client.request(
            "capture", rate=10e6, samples=200_000, channels=0xFFF)

    def test_stop_on(self):
        # Start where SPI's chip select falls, stop where it rises: one
        # transfer, and a tenth as much again after it
        reply, _ = self.ok("capture", rate=10e6, samples=1_000_000, channels=0xFF,
                           trigger="7f", stop_on="7r", pre=1)
        capture = reply["capture"]
        t, stop = capture["trigger_sample"], capture["stop_sample"]
        self.assertEqual(capture["stop_on"], "7r")
        self.assertIsNotNone(stop)
        self.assertEqual(capture["samples"], stop + 1 + max(16, (stop - t) // 10))
        _, data = self.ok("samples", first=stop - 1, last=stop + 1)
        before, after = struct.unpack("<HH", data)
        self.assertTrue(not before & 0x80 and after & 0x80, "D7 rises at the stop")
        reply, _ = self.ok("decode", protocol="spi", clk=4, data=5, cs=7, first=t - 10)
        self.assertEqual([i["v"] for i in reply["items"]], [0x9F, 0, 0, 0])
        # A condition that never holds keeps the whole capture
        reply, _ = self.ok("capture", rate=10e6, samples=100_000, channels=0xFF,
                           stop_on="15r")
        self.assertIsNone(reply["capture"]["stop_sample"])
        self.assertEqual(reply["capture"]["samples"], 100_000)
        self.fails("capture", "stop_on", stop_on="0r,1f")
        type(self).info, _ = self.client.request(
            "capture", rate=10e6, samples=200_000, channels=0xFFF)

    def test_match(self):
        # Triggered where the UART says "Bridge", and where SPI sends 9F 00
        for decoder, values, pre in (({"protocol": "uart", "ch": 1, "baud": 115200},
                                      list(b"Bridge"), 20),
                                     ({"protocol": "spi", "clk": 4, "data": 5, "cs": 7},
                                      [0x9F, 0x00], 10)):
            reply, _ = self.ok("capture", rate=10e6, samples=200_000, channels=0xFF,
                               pre=pre, match={"decoder": decoder, "values": values},
                               duration=5)
            t = reply["capture"]["trigger_sample"]
            self.assertIsNotNone(t)
            reply, _ = self.ok("decode", **decoder)
            items = [i for i in reply["items"] if i["k"] == "data"]
            k = next(n for n, i in enumerate(items) if i["s"] == t)
            self.assertEqual([i["v"] for i in items[k:k + len(values)]], values)
        # Never found: the newest samples, no trigger
        reply, _ = self.ok("capture", rate=10e6, samples=100_000, channels=0xFF,
                           match={"decoder": {"protocol": "uart", "ch": 1, "baud": 115200},
                                  "values": list(b"zzz")}, duration=0.5)
        self.assertIsNone(reply["capture"]["trigger_sample"])
        self.assertEqual(reply["capture"]["samples"], 100_000)
        self.fails("capture", "protocol", match={"decoder": {"protocol": "lin"}, "values": [1]})
        self.fails("capture", "values", match={"decoder": {"protocol": "uart", "ch": 1,
                                                           "baud": 9600}, "values": []})
        type(self).info, _ = self.client.request(
            "capture", rate=10e6, samples=200_000, channels=0xFFF)

    def test_gate(self):
        # Every SPI transfer, from chip select falling to rising, out of a
        # stream: the simulator's are 1 ms apart
        reply, _ = self.ok("capture", rate=10e6, samples=1_000_000, channels=0xFF,
                           trigger="7f", stop_on="7r", gate=True, max_segments=10,
                           margin=32)
        capture = reply["capture"]
        self.assertEqual(capture["segments"], 10)
        reply, data = self.ok("segments")
        self.assertEqual(reply["count"], 10)
        segs = [dict(zip(("first", "last", "start", "stop", "t"), f))
                for f in struct.iter_unpack("<IIIiq", data)]
        for g in segs:
            g["t"] /= 10e6
        self.assertEqual(len(segs), 10)
        self.assertEqual(segs[0]["first"], 0)
        self.assertEqual(segs[-1]["last"], capture["samples"])
        for a, b in zip(segs, segs[1:]):
            self.assertEqual(a["last"], b["first"])
            self.assertAlmostEqual(b["t"] - a["t"], 1e-3, places=9)
        for g in segs:
            self.assertEqual(g["start"] - g["first"], 32)          # the margin
            self.assertEqual(g["last"] - 1 - g["stop"], 32)
        # Decoded segment by segment, measured without the joins
        reply, _ = self.ok("decode", protocol="spi", clk=4, data=5, cs=7)
        self.assertEqual([i["v"] for i in reply["items"]], [0x9F, 0, 0, 0] * 10)
        reply, _ = self.ok("measure", ch=4)
        self.assertAlmostEqual(reply["freq"], 1e6)
        self.assertAlmostEqual(reply["period_max"], 1e-6)
        # An edge search goes on past a join, a pulse stops at it
        reply, _ = self.ok("edge", ch=7, **{"from": segs[0]["stop"] + 1})
        self.assertEqual(reply["sample"], segs[1]["start"])
        reply, _ = self.ok("pulse", ch=7, at=segs[0]["stop"] + 2)
        self.assertEqual(reply["last"], segs[0]["last"])
        self.assertIsNone(reply["width"])
        self.fails("capture", "gate", gate=True, trigger="7f")
        type(self).info, _ = self.client.request(
            "capture", rate=10e6, samples=200_000, channels=0xFFF)

    # -- looking at the capture -------------------------------------------

    def test_view(self):
        reply, data = self.ok("view", width=100)
        self.assertEqual(reply["width"], 100)
        self.assertEqual(len(data), 400)
        columns = [struct.unpack_from("<HH", data, 4 * i) for i in range(100)]
        for any_high, all_high in columns:
            self.assertEqual(all_high & ~any_high, 0)
            self.assertEqual(any_high & ~0xFFF, 0, "only captured channels")
        # 1 kHz on D0 over 20 ms in columns of 0.2 ms: an edge every 2.5
        # columns, so a column in five holds one
        changing = sum(1 for a, b in columns if (a ^ b) & 1)
        self.assertEqual(changing, 20)

    def test_view_narrow(self):
        # Fewer samples than columns: one column per sample
        reply, data = self.ok("view", first=1000, last=1010, width=500)
        self.assertEqual(reply["width"], 10)
        _, raw = self.ok("samples", first=1000, last=1010)
        samples = struct.unpack("<10H", raw)
        for i in range(10):
            any_high, all_high = struct.unpack_from("<HH", data, 4 * i)
            self.assertEqual(any_high, samples[i])
            self.assertEqual(all_high, samples[i])

    def test_view_matches_samples(self):
        # A summary over an odd range agrees with the raw samples
        first, last = 12_345, 67_891
        reply, data = self.ok("view", first=first, last=last, width=7)
        _, raw = self.ok("samples", first=first, last=last)
        samples = struct.unpack("<%dH" % (last - first), raw)
        span = last - first
        for j in range(7):
            a, b = j * span // 7, (j + 1) * span // 7
            want_any = want_all = 0
            want_all = 0xFFFF
            for s in samples[a:b]:
                want_any |= s
                want_all &= s
            self.assertEqual(struct.unpack_from("<HH", data, 4 * j),
                             (want_any, want_all))

    def test_measure(self):
        reply, _ = self.ok("measure", ch=0)
        self.assertAlmostEqual(reply["freq"], 1000.0, places=3)
        self.assertAlmostEqual(reply["duty"], 50.0, places=1)
        self.assertAlmostEqual(reply["period_min"], 1e-3)
        self.assertAlmostEqual(reply["period_max"], 1e-3)
        reply, _ = self.ok("measure", ch=8)
        self.assertAlmostEqual(reply["freq"], 10_000.0, places=2)
        self.assertAlmostEqual(reply["duty"], 25.0, places=1)
        self.assertAlmostEqual(reply["high_min"], 25e-6)
        reply, _ = self.ok("measure", ch=12)     # not captured: flat
        self.assertIsNone(reply["freq"])
        self.assertEqual(reply["rising"], 0)

    def test_pulse(self):
        # D8: 10 kHz, 25 % high, at 10 MHz: 250 samples high, 750 low
        reply, _ = self.ok("pulse", ch=8, at=100_100)
        self.assertEqual(reply["level"], 1)
        self.assertEqual((reply["first"], reply["last"]), (100_000, 100_250))
        self.assertAlmostEqual(reply["width"], 25e-6)
        self.assertAlmostEqual(reply["period"], 100e-6)
        self.assertAlmostEqual(reply["freq"], 10_000.0, places=2)
        self.assertAlmostEqual(reply["duty"], 25.0, places=3)
        reply, _ = self.ok("pulse", ch=8, at=100_500)
        self.assertEqual(reply["level"], 0)
        self.assertAlmostEqual(reply["width"], 75e-6)
        self.assertAlmostEqual(reply["duty"], 25.0, places=3)
        # The first run is cut by the capture's start: no width
        reply, _ = self.ok("pulse", ch=8, at=10)
        self.assertEqual(reply["first"], 0)
        self.assertIsNone(reply["width"])
        # A flat channel is one run, the whole capture
        reply, _ = self.ok("pulse", ch=12, at=5_000)
        self.assertEqual((reply["first"], reply["last"]), (0, 200_000))
        self.assertIsNone(reply["period"])
        self.fails("pulse", "at", ch=8, at=200_000)

    def test_edge(self):
        reply, _ = self.ok("edge", ch=8, **{"from": 100_100})
        self.assertEqual(reply["sample"], 100_250)
        reply, _ = self.ok("edge", ch=8, dir="previous", **{"from": 100_100})
        self.assertEqual(reply["sample"], 100_000)
        reply, _ = self.ok("edge", ch=8, dir="previous", **{"from": 100_000})
        self.assertEqual(reply["sample"], 99_250)
        # Every edge of D0 (1 kHz) by stepping, and none on a flat channel
        at, edges = 0, []
        while at is not None and len(edges) < 100:
            at = self.ok("edge", ch=0, **{"from": at})[0]["sample"]
            edges.append(at)
        self.assertEqual(edges[:3], [5_000, 10_000, 15_000])
        self.assertEqual(edges[-1], None)
        self.assertEqual(len(edges), 40)
        self.assertIsNone(self.ok("edge", ch=12, **{"from": 0})[0]["sample"])

    def test_samples(self):
        reply, data = self.ok("samples")      # all 200 000 of them
        self.assertEqual(len(data), 400_000)
        self.assertEqual((reply["first"], reply["last"]), (0, 200_000))

    # -- decoding ----------------------------------------------------------

    def test_uart(self):
        reply, _ = self.ok("decode", protocol="uart", ch=1, baud=115200)
        text = bytes(i["v"] for i in reply["items"]).decode()
        self.assertIn("Hello from LogicBridge!\r\n", text)
        self.assertFalse(any("err" in i for i in reply["items"]))
        self.fails("decode", "too low", protocol="uart", ch=1, baud=5e6)

    def test_i2c(self):
        reply, _ = self.ok("decode", protocol="i2c", scl=2, sda=3)
        items = reply["items"]
        first = [(i["k"], i.get("v"), i.get("rw"), i.get("ack"))
                 for i in items[:10]]
        self.assertEqual(first, [
            ("start", None, None, None), ("address", 0x3C, "w", True),
            ("data", 0x00, None, True), ("data", 0xAF, None, True),
            ("stop", None, None, None),
            ("start", None, None, None), ("address", 0x48, "r", True),
            ("data", 0x12, None, True), ("data", 0x34, None, False),
            ("stop", None, None, None)])

    def test_spi(self):
        mosi, _ = self.ok("decode", protocol="spi", clk=4, data=5)
        miso, _ = self.ok("decode", protocol="spi", clk=4, data=6)
        self.assertEqual([i["v"] for i in mosi["items"][:8]],
                         [0x9F, 0, 0, 0] * 2)
        self.assertEqual([i["v"] for i in miso["items"][:8]],
                         [0xFF, 0xEF, 0x40, 0x18] * 2)

    def test_i2s(self):
        reply, _ = self.ok("decode", protocol="i2s", bclk=9, ws=10, data=11)
        items = reply["items"]
        self.assertGreater(len(items), 1000)     # 48 kHz x 2 x 20 ms
        # Left then right, each carrying its frame number
        first = items[0]
        if first["lr"] == "r":
            items = items[1:]
        frame = items[0]["v"] - 0x1000
        for n in range(0, 200, 2):
            left, right = items[n], items[n + 1]
            self.assertEqual((left["lr"], right["lr"]), ("l", "r"))
            self.assertEqual(left["v"], 0x1000 + frame + n // 2)
            self.assertEqual(right["v"], 0x8000 + frame + n // 2)
            self.assertEqual(left["ch"], 11)
        # Read as left justified, every word is off by one bit
        wrong, _ = self.ok("decode", protocol="i2s", bclk=9, ws=10, data=11,
                           format="left")
        self.assertNotEqual([i["v"] for i in wrong["items"][2:10]],
                            [i["v"] for i in reply["items"][2:10]])
        self.fails("decode", "format", protocol="i2s", bclk=9, ws=10,
                   data=11, format="dsp")

    def test_one_wire(self):
        self.ok("capture", rate=10e6, samples=200_000, channels=0x1000)
        reply, _ = self.ok("decode", protocol="onewire", ch=12)
        items = reply["items"]
        self.assertEqual(items[0]["k"], "reset")
        self.assertTrue(items[0]["ack"], "a device answered")
        self.assertEqual([i["v"] for i in items[1:10]],
                         [0x33, 0x28, 0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F, 0xAC])
        type(self).info, _ = self.client.request(
            "capture", rate=10e6, samples=200_000, channels=0xFFF)

    def test_can(self):
        self.ok("capture", rate=10e6, samples=40_000, channels=0x2000)
        reply, _ = self.ok("decode", protocol="can", ch=13, bitrate=250000)
        items = reply["items"]
        text = []
        for i in items[:16]:
            t = i["k"] + (" %X" % i["v"] if "v" in i else "")
            if i["k"] == "id":
                t += " ext" if i["ext"] else ""
            if i["k"] == "ack":
                t += " yes" if i["ack"] else " no"
            text.append(t + (" " + i["err"] if "err" in i else ""))
        self.assertEqual(text[:8], ["start", "id 123", "dlc 2", "data CA", "data FE",
                                    text[5], "ack yes", "stop"])
        self.assertTrue(text[5].startswith("crc ") and len(text[5].split()) == 2,
                        "the CRC checks")
        self.assertEqual(text[8:14], ["start", "id 1ABCDEF ext", "dlc 3", "data 1",
                                      "data 2", "data 3"])
        # Read at the wrong bit rate: no frame comes out whole
        reply, _ = self.ok("decode", protocol="can", ch=13, bitrate=200000)
        self.assertFalse(any(i["k"] == "crc" and "err" not in i for i in reply["items"]))
        type(self).info, _ = self.client.request(
            "capture", rate=10e6, samples=200_000, channels=0xFFF)

    def test_ws2812(self):
        self.ok("capture", rate=20e6, samples=100_000, channels=0x4000)
        reply, _ = self.ok("decode", protocol="ws2812", ch=14)
        leds = [(i["n"], i["v"]) for i in reply["items"] if i["k"] == "led"]
        self.assertEqual(leds[:4], [(0, 0xFF0000), (1, 0x00FF00), (2, 0x0000FF),
                                    (3, 0x123456)])
        reply, _ = self.ok("decode", protocol="ws2812", ch=14, order="rgb")
        self.assertEqual([i["v"] for i in reply["items"] if i["k"] == "led"][:2],
                         [0x00FF00, 0xFF0000])
        self.fails("decode", "order", protocol="ws2812", ch=14, order="bgr")
        type(self).info, _ = self.client.request(
            "capture", rate=10e6, samples=200_000, channels=0xFFF)

    def test_spi_chip_select(self):
        mosi, _ = self.ok("decode", protocol="spi", clk=4, data=5, cs=7)
        self.assertEqual([i["v"] for i in mosi["items"][:8]],
                         [0x9F, 0, 0, 0] * 2)
        self.assertEqual(mosi["timeout"], 0)
        # Starting in the middle of a transfer (the transfers start every
        # 10 000 samples and take 320): it is skipped, not misread
        for first in (10_050, 10_100, 10_200):
            middle, _ = self.ok("decode", protocol="spi", clk=4, data=5,
                                cs=7, first=first)
            values = [i["v"] for i in middle["items"]]
            self.assertEqual(values, [0x9F, 0, 0, 0] * (len(values) // 4))
            self.assertGreater(middle["items"][0]["s"], 20_000 - 1)
        # CS active high: the clock only runs while CS is low, so nothing
        wrong, _ = self.ok("decode", protocol="spi", clk=4, data=5, cs=7,
                           cs_active="high")
        self.assertEqual(wrong["items"], [])
        # 16-bit words, framed by CS: two a transfer
        wide, _ = self.ok("decode", protocol="spi", clk=4, data=6, cs=7,
                          width=16)
        self.assertEqual([i["v"] for i in wide["items"][:4]],
                         [0xFFEF, 0x4018] * 2)

    def test_decode_range(self):
        reply, _ = self.ok("decode", protocol="uart", ch=1, baud=115200,
                           first=50_000, last=150_000)
        for i in reply["items"]:
            self.assertTrue(50_000 <= i["s"] <= i["e"] < 150_000)

    # -- the rest ----------------------------------------------------------

    def test_save_vcd(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "c.vcd")
            self.ok("save", path=path, first=0, last=1000)
            with open(path, encoding="ascii") as f:
                text = f.read()
            self.assertIn("$var wire 1 ! D0 $end", text)
            self.assertIn("$var wire 1 ) D8 $end", text)
            self.ok("save", path=path, first=0, last=1000,
                    names={"0": "clock", "8": "pwm out"})
            with open(path, encoding="ascii") as f:
                text = f.read()
            self.assertIn("$var wire 1 ! clock $end", text)
            self.assertIn("$var wire 1 ) pwm_out $end", text)
            self.assertIn("$var wire 1 \" D1 $end", text)

    def test_pwm_and_pins(self):
        # The simulator has no outputs, but the requests are accepted
        self.ok("pwm", ch=1, on=True, freq=1000, duty=25)
        self.fails("pwm", "freq", ch=1, on=True, freq=30e6)
        reply, _ = self.ok("pins")
        self.assertIn("pins", reply)


def other_events(client, count):
    """The next count events that reach client."""
    events = []
    while len(events) < count:
        message, _ = client.receive()
        if "event" in message:
            events.append(message)
    return events


if __name__ == "__main__":
    unittest.main(verbosity=1)
