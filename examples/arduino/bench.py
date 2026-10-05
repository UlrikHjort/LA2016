#!/usr/bin/env python3
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""An automated test bench: the decoders' settings, against the Uno.

    bin/logicbridge-server &
    python3 examples/arduino/bench.py [--port 5027] [--tty /dev/ttyACM0]

For each case it builds logic_demo.c with the case's options, flashes the
Uno, captures through logicbridge-server, decodes with the matching
settings and checks every decoded item against what the program sends:
UART at 9600 baud to 1 Mbaud, with 7 and 8 bits, parity and two stop
bits; SPI in its four modes, lowest bit first, in 16-bit words, with and
without chip select, and from the Uno's SPI hardware at 8 MHz; I2C with
an address that is not acknowledged, and with a repeated start.  Where a
setting can be got wrong, it also decodes with the wrong one, and checks
that this shows.  At the end the Uno runs the plain logic_demo again.

Wiring as in README.md.  Takes about three minutes.
"""

import argparse
import os
import subprocess
import sys
import time

from check_gray import Server

HERE = os.path.dirname(os.path.abspath(__file__))
TEXT = "Hello from Arduino!\r\n"
MOSI = [0x9F, 0x00, 0x00, 0x00]
MISO = [0xFF, 0xEF, 0x40, 0x18]
CHANNELS = 0x1FF


def reverse(byte):
    return int("{:08b}".format(byte)[::-1], 2)


def i2c_text(item):
    if item["k"] in ("start", "stop"):
        return "S" if item["k"] == "start" else "P"
    text = "%02X" % item["v"]
    if item["k"] == "address":
        text = ("R " if item["rw"] == "r" else "W ") + text
    return text if item["ack"] else text + " NAK"


def whole_rounds(words, pattern):
    """(rounds of pattern found, rounds there is room for) from the first
    place the pattern starts"""
    n = len(pattern)
    first = next((k for k in range(len(words) - n + 1) if words[k:k + n] == pattern), None)
    if first is None:
        return 0, max(1, len(words) // n)
    room = (len(words) - first) // n
    return sum(words[first + r * n:first + (r + 1) * n] == pattern for r in range(room)), room


class Bench:
    def __init__(self, server, tty):
        self.server = server
        self.tty = tty
        self.failures = []
        self.flashed = None

    def flash(self, defs):
        if defs == self.flashed:
            return
        print("\nlogic_demo %s" % (defs or "(no options)"))
        subprocess.run(["make", "-s", "-C", HERE, "flash-logic_demo", "PORT=" + self.tty,
                        "DEFS=" + defs], check=True, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
        self.flashed = defs
        time.sleep(2.5)          # the boot loader, then the program

    def capture(self, rate, samples):
        self.server.request("capture", rate=rate, samples=samples, channels=CHANNELS)

    def report(self, ok, text):
        print("  %-4s %s" % ("ok" if ok else "FAIL", text))
        if not ok:
            self.failures.append("%s: %s" % (self.flashed, text))

    # -- UART ------------------------------------------------------------

    def uart(self, baud, bits=8, parity="none", stop=1):
        reply, _ = self.server.request("decode", protocol="uart", ch=1, baud=baud,
                                       bits=bits, parity=parity, stop=stop)
        items = reply["items"]
        text = "".join(chr(i["v"]) for i in items)
        return text.count(TEXT), sum("err" in i for i in items), len(items)

    def check_uart(self, baud, bits=8, parity="none", stop=1):
        slow = baud < 100_000
        self.capture(2e6 if slow else 20e6, 2_000_000 if slow else 4_000_000)
        messages, errors, count = self.uart(baud, bits, parity, stop)
        bit, _ = self.server.request("measure", ch=1)
        real = 1 / bit["high_min"] if bit["high_min"] else 0
        self.report(messages >= 2 and errors == 0,
                    "UART %d baud, %d bits, parity %s, %g stop: %d messages in %d bytes, "
                    "%d errors; a bit is %.2f us (%.0f baud)"
                    % (baud, bits, parity, stop, messages, count, errors,
                       bit["high_min"] * 1e6 if bit["high_min"] else 0, real))
        if parity != "none":
            wrong = "odd" if parity == "even" else "even"
            _, errors, count = self.uart(baud, bits, wrong, stop)
            self.report(count > 0 and errors == count,
                        "     read with parity %s instead: %d of %d bytes in error"
                        % (wrong, errors, count))

    # -- SPI -------------------------------------------------------------

    def spi(self, data, **settings):
        reply, _ = self.server.request("decode", protocol="spi", clk=4, data=data, **settings)
        return [i["v"] for i in reply["items"]]

    def check_spi(self, what, mosi=MOSI, miso=MISO, rate=20e6, samples=2_000_000,
                  capture=True, **settings):
        if capture:
            self.capture(rate, samples)
        for name, channel, want in (("MOSI", 5, mosi), ("MISO", 6, miso)):
            if want is None:
                continue
            values = self.spi(channel, **settings)
            good, room = whole_rounds(values, want)
            self.report(room >= 2 and good == room,
                        "SPI %s, %s: %d words, %d of %d transfers are %s"
                        % (what, name, len(values), good, room,
                           " ".join("%0*X" % (4 if max(want) > 255 else 2, v) for v in want)))

    # -- I2C -------------------------------------------------------------

    def check_i2c(self, what, pattern):
        self.capture(20e6, 2_000_000)
        reply, _ = self.server.request("decode", protocol="i2c", scl=2, sda=3)
        words = [i2c_text(i) for i in reply["items"]]
        good, room = whole_rounds(words, pattern)
        self.report(room >= 2 and good == room,
                    "I2C %s: %d of %d rounds are %s" % (what, good, room, " ".join(pattern)))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5027)
    parser.add_argument("--tty", default="/dev/ttyACM0")
    args = parser.parse_args()
    b = Bench(Server(args.host, args.port), args.tty)

    # The plain program: also what the decoders make of other readings
    b.flash("")
    b.check_uart(115200)
    b.check_spi("mode 0, with chip select", cs=7)
    b.check_spi("mode 0, without chip select (by the pauses)", capture=False)
    b.check_spi("mode 0, as 16-bit words", capture=False, cs=7, width=16,
                mosi=[0x9F00, 0x0000], miso=[0xFFEF, 0x4018])
    b.check_i2c("write and read", ["S", "W 3C", "00", "AF", "P",
                                   "S", "R 48", "12", "34 NAK", "P"])

    for baud in (9600, 57600, 250000, 500000, 1000000):
        b.flash("-DBAUD=%d" % baud)
        b.check_uart(baud)
    b.flash("-DPARITY=1")
    b.check_uart(115200, parity="even")
    b.flash("-DPARITY=2")
    b.check_uart(115200, parity="odd")
    b.flash("-DDATA_BITS=7 -DPARITY=1")
    b.check_uart(115200, bits=7, parity="even")
    b.flash("-DSTOP_BITS=2 -DBAUD=9600")
    b.check_uart(9600, stop=2)

    for mode in (1, 2, 3):
        b.flash("-DSPI_MODE=%d" % mode)
        edge = "rising" if mode in (0, 3) else "falling"
        b.check_spi("mode %d (read on the %s edge), with chip select" % (mode, edge),
                    cs=7, edge=edge)
        b.check_spi("mode %d, without chip select" % mode, capture=False, edge=edge)
    b.flash("-DSPI_LSB_FIRST=1")
    b.check_spi("lowest bit first", cs=7, msb_first=False)
    swapped = b.spi(5, cs=7)
    b.report(swapped[:4] == [reverse(v) for v in MOSI],
             "     read highest bit first instead: %s, the bytes mirrored"
             % " ".join("%02X" % v for v in swapped[:4]))
    for mode in (0, 3):
        b.flash("-DSPI_FAST=1 -DSPI_MODE=%d" % mode)
        b.check_spi("hardware, 8 MHz, mode %d, at 200 MHz" % mode, miso=None,
                    rate=200e6, samples=4_000_000, cs=7)
        b.check_spi("hardware, 8 MHz, mode %d, without chip select" % mode, miso=None,
                    capture=False)
        clock, _ = b.server.request("measure", ch=4)
        print("       clock: %.1f ns a bit (%.2f MHz)"
              % (clock["period_min"] * 1e9, 1e-6 / clock["period_min"]))

    b.flash("-DI2C_VARIANT=1")
    b.check_i2c("address not acknowledged", ["S", "W 3C NAK", "P",
                                             "S", "R 48", "12", "34 NAK", "P"])
    b.flash("-DI2C_VARIANT=2")
    b.check_i2c("repeated start", ["S", "W 3C", "00", "S", "R 3C", "12", "34 NAK", "P"])

    b.flash("")
    print()
    if b.failures:
        print("%d check(s) failed:" % len(b.failures))
        for f in b.failures:
            print("  " + f)
        return 1
    print("All checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
