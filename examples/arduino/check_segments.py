#!/usr/bin/env python3
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Check gated captures (segments) against the Uno's bursts.c.

    make -C examples/arduino flash-bursts
    bin/logicbridge-server &
    python3 examples/arduino/check_segments.py [--port 5027]

The Uno raises D4 around each burst of three UART bytes on D1: A5, the
burst's number N and its complement, and then waits a time that depends
on N, 1 to 12 ms.  The server streams and keeps only each burst, from D4
rising to falling with a margin around it.  Checked, at 2, 20 and 100
MHz: that every burst is there, numbered one after the other, and decodes
right; that the margins are as asked; and that the time the server gives
each segment agrees with what the Uno did: the time from one burst to the
next is the burst, the Uno's wait for N, and the same few microseconds of
the Uno's own every time, to within a sample or so (and the few cycles
the Uno's loops wobble) for every one of the hundreds of segments.
"""

import argparse
import struct
import sys

import numpy as np

from check_gray import Server

failures = []


def report(ok, text):
    print("  %-4s %s" % ("ok" if ok else "FAIL", text))
    if not ok:
        failures.append(text)


def gap_us(n):
    """What bursts.c waits after burst n"""
    return 1000 + 500 * ((37 * n) % 23)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5027)
    args = parser.parse_args()
    server = Server(args.host, args.port)
    fits = []

    for rate, seconds in ((2e6, 5), (20e6, 3), (100e6, 2)):
        print("%g MHz, %d s, D4 rising to falling" % (rate / 1e6, seconds))
        reply, _ = server.request("capture", rate=rate, samples=50_000_000, channels=0x12,
                                  trigger="4r", stop_on="4f", gate=True, duration=seconds)
        c = reply["capture"]
        _, data = server.request("segments")
        segs = [dict(zip(("first", "last", "start", "stop", "at"), f))
                for f in struct.iter_unpack("<IIIiq", data)]
        if len(segs) < 10:
            report(False, "%d segments: is bursts running?" % len(segs))
            continue
        report(len(segs) == c["segments"],
               "%d segments in %.2f s of stream: %d of %d samples kept (%.1f %%)"
               % (len(segs), c["stream_seconds"], c["samples"], c["stream_seconds"] * rate,
                  100 * c["samples"] / (c["stream_seconds"] * rate)))

        # Each segment's bytes; the last may be cut off by the end
        decoded, _ = server.request("decode", protocol="uart", ch=1, baud=115200)
        items, k, bursts = decoded["items"], 0, []
        for g in segs:
            values = []
            while k < len(items) and items[k]["s"] < g["last"]:
                values.append(None if "err" in items[k] else items[k]["v"])
                k += 1
            bursts.append(values)
        whole = segs[:-1]
        ok = all(len(b) == 3 and b[0] == 0xA5 and b[2] == (~b[1] & 0xFF) for b in bursts[:-1])
        numbers = [b[1] for b in bursts[:-1]] if ok else []
        steps = all((b - a) % 256 == 1 for a, b in zip(numbers, numbers[1:]))
        report(ok and steps,
               "every burst decoded, A5 N ~N, numbered %s .. %s, none missing"
               % (numbers[0] if numbers else "?", numbers[-1] if numbers else "?"))
        margin = max(32, int(rate * 100e-6))
        report(all(g["start"] - g["first"] == margin and g["last"] - 1 - g["stop"] == margin
                   for g in whole),
               "a margin of %d samples (100 us) before and after each" % margin)
        if not (ok and steps):
            continue

        # From one start to the next: the burst, the wait for N, and a
        # constant of the Uno's; the Uno's clock a little slow
        start = [(g["at"] + g["start"] - g["first"]) / rate for g in segs]
        burst = np.array([(g["stop"] - g["start"]) / rate for g in whole])
        gaps = np.array([gap_us(n) * 1e-6 for n in numbers])
        rest = np.diff(start) - burst - gaps
        A = np.vstack([np.ones_like(gaps), gaps]).T
        (const, slope), *_ = np.linalg.lstsq(A, rest, rcond=None)
        worst = np.abs(rest - A @ (const, slope)).max()
        fits.append((const, slope))
        # Two samples, and the Uno's waiting loops, which poll a few cycles
        # (0.06 us each) at a time
        report(worst <= 2 / rate + 0.4e-6,
               "segment times: the Uno's %.2f us and %.3f %% slow, within %.2f us for all %d"
               % (const * 1e6, slope * 100, worst * 1e6, len(rest)))

    if len(fits) > 1:
        print("At every rate")
        consts = [f[0] for f in fits]
        slopes = [f[1] for f in fits]
        report(max(consts) - min(consts) < 1e-6 and max(slopes) - min(slopes) < 1e-4,
               "the same Uno: %s us, %s %%"
               % (", ".join("%.2f" % (x * 1e6) for x in consts),
                  ", ".join("%.3f" % (x * 100) for x in slopes)))

    print()
    if failures:
        print("%d check(s) failed" % len(failures))
        return 1
    print("All checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
