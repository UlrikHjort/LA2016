#!/usr/bin/env python3
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Check start and stop conditions against the Uno's logic_demo.c.

    bin/logicbridge-server &
    python3 examples/arduino/check_stop.py [--port 5027]

The analyzer starts a capture on its trigger; the server ends it where a
stop condition is met, and cuts it a tenth as much again after that.
Checked on the program's SPI chip select (D7), which is low for each
transfer: from its fall to its rise is exactly one transfer, 9F 00 00 00
out and FF EF 40 18 back, at 20 and at 200 MHz; from its rise to its fall
is the gap between two transfers, with the I2C round in it and no SPI;
an edge and a level together stop on the first clock edge of a
transfer; and a stream told to stop ends as soon as the condition comes,
long before its samples are all in.
"""

import argparse
import sys
import time

from check_gray import Server

CHANNELS = 0x1FF
MOSI = [0x9F, 0x00, 0x00, 0x00]
MISO = [0xFF, 0xEF, 0x40, 0x18]

failures = []


def report(ok, text):
    print("  %-4s %s" % ("ok" if ok else "FAIL", text))
    if not ok:
        failures.append(text)


def i2c_text(item):
    if item["k"] in ("start", "stop"):
        return "S" if item["k"] == "start" else "P"
    text = ("%s %02X" % ("R" if item["rw"] == "r" else "W", item["v"])
            if item["k"] == "address" else "%02X" % item["v"])
    return text if item["ack"] else text + " NAK"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5027)
    args = parser.parse_args()
    server = Server(args.host, args.port)

    def capture(**members):
        started = time.time()
        reply, _ = server.request("capture", channels=CHANNELS, timeout=5, **members)
        return reply["capture"], time.time() - started

    def kept_after(c, start):
        return c["samples"] - 1 - c["stop_sample"] == max(16, (c["stop_sample"] - start) // 10)

    print("From chip select falling to rising: one SPI transfer")
    for rate in (20e6, 200e6):
        c, _ = capture(rate=rate, samples=10_000_000, trigger="7f", stop_on="7r", pre=1)
        t, stop = c["trigger_sample"], c["stop_sample"]
        if t is None or stop is None:
            report(False, "%g MHz: trigger %s, stop %s: is logic_demo running?"
                   % (rate / 1e6, t, stop))
            continue
        d7 = (server.samples(t, stop + 1) >> 7) & 1
        mosi, _ = server.request("decode", protocol="spi", clk=4, data=5, cs=7, first=t - 2)
        miso, _ = server.request("decode", protocol="spi", clk=4, data=6, cs=7, first=t - 2)
        report(d7[:-1].max() == 0 and d7[-1] == 1 and kept_after(c, t)
               and [i["v"] for i in mosi["items"]] == MOSI
               and [i["v"] for i in miso["items"]] == MISO,
               "%3g MHz: stopped %.1f us after the trigger, D7 low all through; "
               "MOSI %s, MISO %s; %d samples kept"
               % (rate / 1e6, (stop - t) / rate * 1e6,
                  " ".join("%02X" % i["v"] for i in mosi["items"]),
                  " ".join("%02X" % i["v"] for i in miso["items"]), c["samples"]))

    print("From chip select rising to falling: the gap between two transfers")
    c, _ = capture(rate=20e6, samples=10_000_000, trigger="7r", stop_on="7f", pre=1)
    t, stop = c["trigger_sample"], c["stop_sample"]
    if t is None or stop is None:
        report(False, "trigger %s, stop %s" % (t, stop))
    else:
        i2c, _ = server.request("decode", protocol="i2c", scl=2, sda=3, first=t, last=stop)
        spi, _ = server.request("decode", protocol="spi", clk=4, data=5, cs=7, first=t,
                                last=stop)
        round_ = " ".join(i2c_text(i) for i in i2c["items"])
        report(round_ == "S W 3C 00 AF P S R 48 12 34 NAK P" and not spi["items"]
               and kept_after(c, t),
               "%.2f ms: I2C %s; %d SPI words" % ((stop - t) / 20e3, round_, len(spi["items"])))

    print("An edge and a level: the first clock edge while chip select is low")
    c, _ = capture(rate=200e6, samples=1_000_000, trigger="7f", stop_on="4r,7l", pre=1)
    t, stop = c["trigger_sample"], c["stop_sample"]
    ok = t is not None and stop is not None
    if ok:
        pair = server.samples(stop - 1, stop + 1)
        clocks = ((server.samples(t, stop) >> 4) & 1)
        ok = (not pair[0] & 0x10 and pair[1] & 0x10 and not pair[1] & 0x80
              and clocks.max() == 0)
    report(ok, "stopped at the first rise of D4, %s after the trigger"
           % ("%.2f us" % ((stop - t) / 200) if ok else "?"))

    print("A stream ends where its stop condition comes")
    c, took = capture(rate=10e6, samples=100_000_000, stop_on="7f", stream=True)
    stop = c["stop_sample"]
    ok = stop is not None
    if ok:
        pair = server.samples(stop - 1, stop + 1)
        ok = bool(pair[0] & 0x80) and not pair[1] & 0x80 and took < 3
    report(ok, "asked for 10 s at 10 MHz: ended after %.1f s with %d samples, D7 falling at %s"
           % (took, c["samples"], stop))

    print()
    if failures:
        print("%d check(s) failed" % len(failures))
        return 1
    print("All checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
