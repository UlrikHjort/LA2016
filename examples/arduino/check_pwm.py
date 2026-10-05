#!/usr/bin/env python3
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Check the Uno's PWM signals (pwm_demo.c), measured by the analyzer.

    bin/logicbridge-server &
    python3 examples/arduino/check_pwm.py [--port 5027] [--tty /dev/ttyACM0]
                                          [--plot FILE.png]

Flashes pwm_demo, and checks:

- the half bridge on D0 (high side) and D7 (low side): 20 kHz, never both
  on, 500 ns of dead time at every switch, and the duty cycle ramping
  10 .. 90 % and back;
- the PWM "DAC" on D5 and D8: every pulse width read back as the value
  that made it, giving the program's sine table exactly, step for step,
  the cosine a quarter period ahead, and D4 marking the sine's start;
- built with -DSERVO, two servo signals: 50 Hz, D7 at 1.5 ms, D0
  sweeping 1.0 .. 2.0 ms in steps of 10 us.

At the end the Uno runs logic_demo again, for the other checks.  --plot
draws what was read back.  Wiring as in README.md.
"""

import argparse
import math
import os
import subprocess
import sys
import time

import numpy as np

from check_gray import Server

HERE = os.path.dirname(os.path.abspath(__file__))
CYCLE = 1 / 16e6                       # the Uno's clock
SINE = [round(128 + 120 * math.sin(2 * math.pi * i / 256)) for i in range(256)]

failures = []


def report(ok, text):
    print("  %-4s %s" % ("ok" if ok else "FAIL", text))
    if not ok:
        failures.append(text)


def flash(tty, program, defs=""):
    subprocess.run(["make", "-s", "-C", HERE, "flash-" + program, "PORT=" + tty,
                    "DEFS=" + defs], check=True, stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL)
    time.sleep(2.5)                    # the boot loader, then the program


def edges(bits):
    """Samples where bits rises, and where it falls"""
    d = np.diff(bits.astype(np.int8))
    return np.flatnonzero(d == 1) + 1, np.flatnonzero(d == -1) + 1


def pulses(bits):
    """(start, width) of each complete high pulse, in samples"""
    rise, fall = edges(bits)
    fall = fall[fall > rise[0]] if len(rise) else fall
    n = min(len(rise), len(fall))
    return rise[:n], fall[:n] - rise[:n]


def capture(server, rate, samples, channels, **members):
    reply, _ = server.request("capture", rate=rate, samples=samples, channels=channels,
                              timeout=5, **members)
    c = reply["capture"]
    return c, server.samples(0, c["samples"])


def bridge(server, plot):
    print("Half bridge: D0 high side, D7 low side")
    rate = 100e6
    c, s = capture(server, rate, 1_000_000, 0x81)
    hi, lo = (s & 1).astype(bool), (s >> 7 & 1).astype(bool)
    hi_rise, hi_fall = edges(hi)
    lo_rise, lo_fall = edges(lo)
    if len(hi_rise) < 10 or len(lo_rise) < 10:
        report(False, "no PWM on D0 and D7: is pwm_demo running?")
        return
    freq = rate * (len(hi_rise) - 1) / (hi_rise[-1] - hi_rise[0])
    report(abs(freq - 20e3) < 40, "%.1f Hz (want 20 kHz)" % freq)
    both = int(np.count_nonzero(hi & lo))
    report(both == 0, "both on together: %d samples of %d" % (both, len(s)))
    #  The dead times: from one side off to the other on, both ways
    dead = []
    for off, on in ((hi_fall, lo_rise), (lo_fall, hi_rise)):
        k = np.searchsorted(on, off)
        ok = k < len(on)
        dead.extend((on[k[ok]] - off[ok]) / rate)
    dead = np.array(dead) * 1e9
    report(len(dead) > 300 and 480 <= dead.min() and dead.max() <= 520,
           "dead time at %d switches: %.0f .. %.0f ns (want 500 ns)"
           % (len(dead), dead.min(), dead.max()))

    #  The ramp: the duty cycle over 8 s, in windows of 100 ms
    rate = 1e6
    c, s = capture(server, rate, 8_000_000, 0x01)
    duty = (s & 1).reshape(80, -1).mean(axis=1) * 100
    turns = int(np.count_nonzero(np.diff(np.sign(np.diff(duty))) != 0))
    slope = np.median(np.abs(np.diff(duty))) / 0.1
    report(9 < duty.min() < 11.5 and 88.5 < duty.max() < 91 and abs(slope - 25) < 1.5,
           "duty cycle over 8 s: %.1f .. %.1f %%, changing %.1f %%/s (want 10 .. 90, 25 %%/s)"
           % (duty.min(), duty.max(), slope))
    if plot is not None:
        plot["ramp"] = (np.arange(80) * 0.1 + 0.05, duty)
    del turns


def dac(server, plot):
    print("PWM DAC: a sine on D5, a cosine on D8, D4 at the sine's start")
    rate = 200e6
    c, s = capture(server, rate, 2_000_000, 0x130, trigger="4r", pre=5)
    t = c["trigger_sample"]
    if t is None:
        report(False, "no trigger on D4: is pwm_demo running?")
        return
    found = {}
    for ch, name, shift in ((5, "sine", 0), (8, "cosine", 64)):
        start, width = pulses((s >> ch & 1).astype(bool))
        #  High for value + 1 clock cycles
        values = np.rint(width / rate / CYCLE).astype(int) - 1
        #  The first period after the mark carries step 0
        first = int(np.searchsorted(start, t))
        steps = values[first:]
        want = np.array([SINE[(k + shift) % 256] for k in range(len(steps))])
        wrong = int(np.count_nonzero(steps != want))
        report(len(steps) > 512 and wrong == 0,
               "%s: %d pulses read back as values %d .. %d, the table %s, from step %d "
               "at the mark; %d wrong"
               % (name, len(steps), steps.min(), steps.max(),
                  "%.1f times over" % (len(steps) / 256), shift, wrong))
        found[name] = (start[first:] - t) / rate, steps
    rise, _ = edges((s >> 4 & 1).astype(bool))
    if len(rise) >= 2:
        period = (rise[-1] - rise[0]) / (len(rise) - 1) / rate
        report(abs(1 / period - 62.5e3 / 256) < 0.5,
               "the sine's frequency: %.2f Hz (want 62.5 kHz / 256 = 244.14 Hz)" % (1 / period))
    if plot is not None:
        plot["dac"] = found


def servo(server, plot):
    print("Servos (pwm_demo -DSERVO): D0 sweeping, D7 in the middle")
    rate = 1e6
    c, s = capture(server, rate, 5_000_000, 0x81)
    start0, width0 = pulses((s & 1).astype(bool))
    start7, width7 = pulses((s >> 7 & 1).astype(bool))
    if len(width0) < 50 or len(width7) < 50:
        report(False, "no servo pulses on D0 and D7: is pwm_demo -DSERVO running?")
        return
    period = (start7[-1] - start7[0]) / (len(start7) - 1) / rate
    report(abs(period - 0.020) < 0.00005, "frame %.3f ms (want 20 ms)" % (period * 1e3))
    w7 = width7 / rate * 1e6
    report(1498 <= w7.min() and w7.max() <= 1504,
           "D7: %d pulses of %.0f .. %.0f us (want 1500)" % (len(w7), w7.min(), w7.max()))
    w0 = width0 / rate * 1e6
    steps = np.abs(np.diff(w0))
    report(997 <= w0.min() <= 1012 and 1990 <= w0.max() <= 2005
           and np.all((steps >= 8) & (steps <= 12)),
           "D0: %d pulses, %.0f .. %.0f us, each %.0f .. %.0f us from the one before "
           "(want 1000 .. 2000, steps of 10)"
           % (len(w0), w0.min(), w0.max(), steps.min(), steps.max()))
    if plot is not None:
        plot["servo"] = (start0 / rate, w0, start7 / rate, w7)


def draw(plot, path):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    fig, axes = plt.subplots(1, 3, figsize=(13, 3.6), constrained_layout=True)
    a = axes[0]
    if "dac" in plot:
        for name, colour in (("sine", "#2f9e44"), ("cosine", "#8a8a8a")):
            t, v = plot["dac"][name]
            a.step(t * 1e3, v, where="post", color=colour, label="%s (D%d)"
                   % (name, 5 if name == "sine" else 8))
        a.set_xlim(0, 8.2)
        a.legend(loc="lower left", fontsize=8)
    a.set_title("PWM DAC: each pulse's width, as a value")
    a.set_xlabel("ms after D4 rises")
    a.set_ylabel("value (high for value + 1 cycles)")
    a = axes[1]
    if "ramp" in plot:
        a.plot(*plot["ramp"], color="#222222", marker=".")
    a.set_title("Half bridge: D0's duty cycle")
    a.set_xlabel("s")
    a.set_ylabel("% high, in 100 ms windows")
    a = axes[2]
    if "servo" in plot:
        t0, w0, t7, w7 = plot["servo"]
        a.plot(t0, w0, ".", markersize=3, color="#222222", label="D0, sweeping")
        a.plot(t7, w7, ".", markersize=3, color="#9c4fd6", label="D7, in the middle")
        a.legend(loc="lower right", fontsize=8)
    a.set_title("Servos: each pulse's width")
    a.set_xlabel("s")
    a.set_ylabel("µs")
    for a in axes:
        a.grid(alpha=0.3)
    fig.savefig(path, dpi=90)
    print("Wrote", path)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5027)
    parser.add_argument("--tty", default="/dev/ttyACM0")
    parser.add_argument("--plot", help="draw what was read back into this PNG")
    args = parser.parse_args()
    server = Server(args.host, args.port)
    plot = {} if args.plot else None

    try:
        flash(args.tty, "pwm_demo")
        bridge(server, plot)
        dac(server, plot)
        flash(args.tty, "pwm_demo", "-DSERVO")
        servo(server, plot)
    finally:
        flash(args.tty, "logic_demo")
    if plot is not None:
        draw(plot, args.plot)

    print()
    if failures:
        print("%d check(s) failed" % len(failures))
        return 1
    print("All checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
