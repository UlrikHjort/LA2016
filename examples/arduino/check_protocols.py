#!/usr/bin/env python3
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Check the 1-Wire, CAN and WS2812 decoders against the Uno's protocols.c.

    bin/logicbridge-server &
    python3 examples/arduino/check_protocols.py [--port 5027] [--tty /dev/ttyACM0]

Flashes protocols, captures at 20 and at 8 MHz, decodes the three buses
and compares every item with what the program sends: on D0 the 1-Wire
reading of a DS18B20 (presence, Skip ROM, Read Scratchpad, nine bytes
with their CRC; Read ROM, the ROM code with its CRC); on D7 eight WS2812
LEDs, a palette turned by one LED each frame; on D8 CAN at 125 kbit/s, a
standard frame counting, an extended one and a remote one, with every
sixteenth standard frame's CRC wrong on purpose, which must be found.  At
the end the Uno runs logic_demo again.  Wiring as in README.md.
"""

import argparse
import os
import subprocess
import sys
import time

from check_gray import Server

HERE = os.path.dirname(os.path.abspath(__file__))
SCRATCHPAD = [0x91, 0x01, 0x4B, 0x46, 0x7F, 0xFF, 0x0C, 0x10]
ROM = [0x28, 0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F]
PALETTE = [0xFF0000, 0xFF8000, 0xFFFF00, 0x00FF00, 0x00FFFF, 0x0000FF, 0x8000FF, 0x202020]

failures = []


def report(ok, text):
    print("  %-4s %s" % ("ok" if ok else "FAIL", text))
    if not ok:
        failures.append(text)


def flash(tty, program):
    subprocess.run(["make", "-s", "-C", HERE, "flash-" + program, "PORT=" + tty],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(2.5)


def crc8(data):
    c = 0
    for b in data:
        for _ in range(8):
            mix = (c ^ b) & 1
            c >>= 1
            if mix:
                c ^= 0x8C
            b >>= 1
    return c


def split(items, kind):
    """Items cut into groups, each starting with an item of kind"""
    groups = []
    for it in items:
        if it["k"] == kind:
            groups.append([])
        if groups:
            groups[-1].append(it)
    return groups


def one_wire(server):
    reply, _ = server.request("decode", protocol="onewire", ch=0)
    groups = split(reply["items"], "reset")[:-1]       # the last may be cut off
    want_scratch = [0xCC, 0xBE] + SCRATCHPAD + [crc8(SCRATCHPAD)]
    want_rom = [0x33] + ROM + [crc8(ROM)]
    ok = len(groups) >= 6
    for g in groups:
        ok = ok and g[0]["ack"] and [i["v"] for i in g[1:]] in (want_scratch, want_rom)
    temperature = (SCRATCHPAD[1] << 8 | SCRATCHPAD[0]) / 16
    report(ok, "1-Wire on D0: %d transactions, each a reset with presence, then "
           "CC BE and the scratchpad (%.4f degrees), or 33 and the ROM code, "
           "CRCs right" % (len(groups), temperature))


def ws2812(server):
    reply, _ = server.request("decode", protocol="ws2812", ch=7)
    chains, chain = [], []
    for it in reply["items"]:
        if it["k"] == "led":
            chain.append(it)
        elif it["k"] == "reset" and chain:
            chains.append(chain)
            chain = []
    turns = []
    ok = len(chains) >= 5
    for c in chains:
        colours = [i["v"] for i in c]
        turn = PALETTE.index(colours[0]) if colours and colours[0] in PALETTE else -1
        ok = ok and [i["n"] for i in c] == list(range(8)) and \
            colours == [PALETTE[(k + turn) % 8] for k in range(8)]
        turns.append(turn)
    ok = ok and all((b - a) % 8 == 1 for a, b in zip(turns, turns[1:]))
    report(ok, "WS2812 on D7: %d frames of 8 LEDs, the palette turned by one each time"
           % len(chains))


def can(server):
    reply, _ = server.request("decode", protocol="can", ch=8, bitrate=125000)
    frames = split(reply["items"], "start")[:-1]
    counts, bad, wrong = [], 0, []
    for f in frames:
        kinds = {i["k"]: i for i in f}
        data = [i["v"] for i in f if i["k"] == "data"]
        ident = kinds.get("id", {})
        crc_bad = kinds.get("crc", {}).get("err") == "crc"
        acked = kinds.get("ack", {}).get("ack")
        if ident.get("v") == 0x0C1 and not ident["ext"]:
            n = data[0] if data else -1
            should_fail = n % 16 == 15
            good = (kinds["dlc"]["v"] == 4 and data == [n, n ^ 0xFF, 0xCA, 0xFE]
                    and crc_bad == should_fail and acked == (not should_fail))
            counts.append(n)
            bad += crc_bad
        elif ident.get("v") == 0x18DAF110 and ident["ext"]:
            good = data == [0x02, 0x01, 0x0C] and not crc_bad and acked
        elif ident.get("v") == 0x7DF and ident["rtr"]:
            good = kinds["dlc"]["v"] == 0 and not data and not crc_bad and acked
        else:
            good = False
        if not good:
            wrong.append(f)
    steps = all((b - a) % 256 == 1 for a, b in zip(counts, counts[1:]))
    report(not wrong and len(frames) >= 15 and steps,
           "CAN on D8: %d frames, standard 0C1 counting %s .. %s, extended "
           "18DAF110, remote 7DF; %d wrong CRC found, as sent; %d frames wrong"
           % (len(frames), counts[0] if counts else "?", counts[-1] if counts else "?",
              bad, len(wrong)))
    return bad


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5027)
    parser.add_argument("--tty", default="/dev/ttyACM0")
    args = parser.parse_args()
    server = Server(args.host, args.port)
    try:
        flash(args.tty, "protocols")
        bad = 0
        for rate, samples in ((20e6, 10_000_000), (8e6, 4_000_000)):
            print("%g MHz, %.2f s" % (rate / 1e6, samples / rate))
            server.request("capture", rate=rate, samples=samples, channels=0x181)
            one_wire(server)
            ws2812(server)
            bad += can(server)
        report(bad > 0, "the CRC errors sent on purpose were seen")
    finally:
        flash(args.tty, "logic_demo")
    print()
    if failures:
        print("%d check(s) failed" % len(failures))
        return 1
    print("All checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
