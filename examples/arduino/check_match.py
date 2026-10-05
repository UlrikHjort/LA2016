#!/usr/bin/env python3
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Check triggers on decoded data against the Uno's logic_demo.c.

    bin/logicbridge-server &
    python3 examples/arduino/check_match.py [--port 5027]

The analyzer streams, and the server decodes as the samples come and
starts the capture where the decoder finds given values one after the
other.  Checked: where the UART says "Arduino", at 2 and 20 MHz and with
10 and 50 % before the trigger; where SPI's MISO answers EF 40; where
I2C reads 12 from 48h (the address and then the byte); that the trigger
is at the very first sample of the first value; and that values that
never come give no trigger, and end at the time asked.
"""

import argparse
import sys
import time

from check_gray import Server

UART = {"protocol": "uart", "ch": 1, "baud": 115200}
SPI_MISO = {"protocol": "spi", "clk": 4, "data": 6, "cs": 7}
I2C = {"protocol": "i2c", "scl": 2, "sda": 3}

failures = []


def report(ok, text):
    print("  %-4s %s" % ("ok" if ok else "FAIL", text))
    if not ok:
        failures.append(text)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5027)
    args = parser.parse_args()
    server = Server(args.host, args.port)

    def capture(decoder, values, rate, pre, samples=1_000_000, duration=5):
        started = time.time()
        reply, _ = server.request("capture", rate=rate, samples=samples, channels=0x1FF,
                                  pre=pre, match={"decoder": decoder, "values": values},
                                  duration=duration)
        return reply["capture"], time.time() - started

    def at_trigger(c, decoder, n):
        """The n values the decoder finds from the trigger on"""
        reply, _ = server.request("decode", **decoder)
        values = [i for i in reply["items"] if i["k"] in ("data", "address")]
        k = next((j for j, i in enumerate(values) if i["s"] == c["trigger_sample"]), None)
        return None if k is None else [i["v"] for i in values[k:k + n]]

    print("UART on D1: \"Arduino\"")
    for rate, pre in ((2e6, 10), (20e6, 10), (20e6, 50)):
        c, took = capture(UART, list(b"Arduino"), rate, pre)
        t = c["trigger_sample"]
        got = at_trigger(c, UART, 7) if t is not None else None
        report(got == list(b"Arduino") and abs(t - c["samples"] * pre / 100) < 2,
               "%2g MHz, %2d %% before: triggered at sample %s of %d, %r from there, after %.1f s"
               % (rate / 1e6, pre, t, c["samples"], bytes(got) if got else got, took))

    print("SPI MISO on D6: EF 40")
    c, took = capture(SPI_MISO, [0xEF, 0x40], 20e6, 20)
    got = at_trigger(c, SPI_MISO, 2) if c["trigger_sample"] is not None else None
    report(got == [0xEF, 0x40], "triggered at sample %s: %s from there"
           % (c["trigger_sample"], " ".join("%02X" % v for v in got) if got else got))

    print("I2C on D2, D3: a read of 12 from 48h")
    c, took = capture(I2C, [0x48, 0x12], 10e6, 20)
    got = at_trigger(c, I2C, 2) if c["trigger_sample"] is not None else None
    report(got == [0x48, 0x12], "triggered at sample %s: address %s, then %s"
           % (c["trigger_sample"], "%02X" % got[0] if got else "?",
              "%02X" % got[1] if got else "?"))

    print("Values that never come")
    c, took = capture(UART, list(b"Zebra"), 2e6, 10, duration=1.5)
    report(c["trigger_sample"] is None and 1.4 < took < 3,
           "no trigger; ended after %.1f s (1.5 asked) with the newest %d samples"
           % (took, c["samples"]))

    print()
    if failures:
        print("%d check(s) failed" % len(failures))
        return 1
    print("All checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
