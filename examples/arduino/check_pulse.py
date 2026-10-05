#!/usr/bin/env python3
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Check the trigger and long, quiet captures against the Uno's pulse.c.

    make -C examples/arduino flash-pulse
    bin/logicbridge-server &
    python3 examples/arduino/check_pulse.py [--port 5027]

The Uno keeps D0 low and once a second makes a pulse of one clock cycle,
62.5 ns; D7 is high all the time and D8 low.  Checked: that a trigger on
the pulse catches it, at 200 MHz, and shows its width; that levels on
other channels are respected (and a condition that is never met does not
trigger); and that a capture of two seconds at 100 MHz, 200 million
samples of almost nothing, comes back with both of its pulses, a second
apart.
"""

import argparse
import sys
import time

from check_gray import Server

CHANNELS = 0x181          # D0, D7, D8


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5027)
    args = parser.parse_args()
    server = Server(args.host, args.port)
    failures = []

    def report(ok, text):
        print("  %-4s %s" % ("ok" if ok else "FAIL", text))
        if not ok:
            failures.append(text)

    def capture(**members):
        started = time.time()
        reply, _ = server.request("capture", channels=CHANNELS, **members)
        return reply["capture"], time.time() - started

    print("Trigger on a pulse of 62.5 ns, once a second")
    c, took = capture(rate=200e6, samples=1_000_000, trigger="0r", pre=50, timeout=5)
    t = c["trigger_sample"]
    if t is None:
        report(False, "0r at 200 MHz: no trigger in 5 s: is pulse running?")
    else:
        m, _ = server.request("measure", ch=0)
        width = (m["high_min"] or 0) * 1e9
        #  The share before the trigger is kept to within a percent or so:
        #  a quiet signal is stored in runs, and the share is counted in those
        report(m["rising"] == 1 and 50 <= width <= 75 and abs(t - 500_000) < 10_000,
               "0r at 200 MHz: triggered at sample %d after %.1f s, one pulse, %.0f ns wide"
               % (t, took, width))
        levels = server.samples(t, t + 1)[0]
        report(levels & 0x181 == 0x081, "at the trigger D0 and D7 are high, D8 low")

    c, took = capture(rate=200e6, samples=100_000, trigger="0r,7h,8l", pre=10, timeout=5)
    report(c["trigger_sample"] is not None,
           "0r,7h,8l: triggered (%s)" % c["trigger_sample"])
    c, took = capture(rate=200e6, samples=100_000, trigger="0r,7l", pre=10, timeout=3)
    report(c["trigger_sample"] is None,
           "0r,7l (D7 is never low): no trigger in %.1f s" % took)
    c, took = capture(rate=200e6, samples=100_000, trigger="0f,8l", pre=10, timeout=5)
    t = c["trigger_sample"]
    ok = t is not None
    if ok:
        pair = server.samples(t - 1, t + 1)
        ok = bool(pair[0] & 1) and not pair[1] & 1
    report(ok, "0f,8l: triggered where the pulse ends (%s)" % t)

    print("Two seconds at 100 MHz: 200 million samples, two pulses")
    c, took = capture(rate=100e6, samples=200_000_000, trigger="0r", pre=1, timeout=5)
    m, _ = server.request("measure", ch=0)
    period = m["period_min"] or 0
    report(c["samples"] == 200_000_000 and m["rising"] == 2
           and 0.99 < period < 1.01 and 50e-9 <= (m["high_min"] or 0) <= 75e-9,
           "%d samples in %.1f s: %d pulses, %.6f s apart, %.0f ns wide"
           % (c["samples"], took, m["rising"], period, (m["high_max"] or 0) * 1e9))

    print()
    if failures:
        print("%d check(s) failed" % len(failures))
        return 1
    print("All checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
