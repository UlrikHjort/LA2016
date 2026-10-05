#!/usr/bin/env python3
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Check captures sample by sample against the Uno's gray_counter.c.

    make -C examples/arduino flash-gray_counter
    bin/logicbridge-server &
    python3 examples/arduino/check_gray.py [--port 5027] [--quick]

The Uno counts in Gray code on analyzer channels D0 .. D8, a step every
6.5 us, exactly the same every time round.  So in a capture

  - every change must be the next step of the sequence: one bit, the
    right one (a sample lost, doubled or out of place breaks that, as
    does a channel on the wrong bit);
  - the changes must keep the counter's steady rhythm from the first
    sample to the last: a single sample lost or doubled anywhere shifts
    all that follows by one, and shows.

This is checked for captures into the analyzer's memory at every rate, and
for streams.  Then the trigger: for a list of conditions, that the capture
triggers where the condition is met (or never, for one that cannot be),
with the asked share of the samples before it.  Needs numpy.
"""

import argparse
import json
import socket
import sys
import time

import numpy as np

CHANNELS = 0x1FF
STEPS = 512

# Gray code to step number
GRAY_INDEX = np.zeros(STEPS, dtype=np.int32)
for n in range(STEPS):
    GRAY_INDEX[n ^ (n >> 1)] = n


class Server:
    def __init__(self, host, port):
        self.sock = socket.create_connection((host, port), timeout=120)
        self.file = self.sock.makefile("rb")
        self.hello = self.receive()[0]

    def receive(self):
        message = json.loads(self.file.readline())
        payload = self.file.read(message["bytes"]) if "bytes" in message else b""
        return message, payload

    def request(self, cmd, **members):
        members.update(cmd=cmd, id=1)
        self.sock.sendall((json.dumps(members) + "\n").encode())
        while True:
            message, payload = self.receive()
            if "event" in message:
                continue
            if not message["ok"]:
                raise RuntimeError("%s: %s" % (cmd, message["error"]))
            return message, payload

    def samples(self, first, last):
        """Samples first .. last - 1 as a numpy array"""
        parts = []
        for start in range(first, last, 1_000_000):
            _, data = self.request("samples", first=start,
                                   last=min(last, start + 1_000_000))
            parts.append(np.frombuffer(data, dtype="<u2"))
        return np.concatenate(parts)


def check_sequence(samples):
    """(changes, problems) of a capture of the Gray counter"""
    values = samples & CHANNELS
    change = np.flatnonzero(values[1:] != values[:-1]) + 1
    if len(change) < 3 * STEPS:
        return len(change), ["only %d changes: is gray_counter running?" % len(change)]
    steps = GRAY_INDEX[values[np.concatenate(([0], change))]]
    problems = []

    # Each change is the next step
    wrong = np.flatnonzero((steps[1:] - steps[:-1]) % STEPS != 1)
    for k in wrong[:3]:
        problems.append("at sample %d: step %d follows step %d"
                        % (change[k], steps[k + 1], steps[k]))
    if len(wrong) > 3:
        problems.append("... and %d more out of sequence" % (len(wrong) - 3))

    if len(wrong):
        return len(change), problems

    # Each step lasts the same every time round, within a sample either
    # way (a step that is a whole number of samples long can come out one
    # more or one less, as both its edges fall on a sampling instant).
    # The first and last runs of the capture are cut short: not those.
    lengths = change[1:] - change[:-1]
    which = steps[1:-1]
    low = np.full(STEPS, np.iinfo(np.int64).max)
    high = np.zeros(STEPS, dtype=np.int64)
    np.minimum.at(low, which, lengths)
    np.maximum.at(high, which, lengths)
    seen = high > 0
    if int((high - low)[seen].max()) > 2:
        step = int(np.argmax(np.where(seen, high - low, -1)))
        problems.append("step %d lasts %d .. %d samples" % (step, low[step], high[step]))

    # And the changes keep the counter's steady rhythm: a sample lost or
    # doubled anywhere would shift all that follows by one.  Take from
    # each change's position its round's share of the time and its step's
    # own place in the round; what is left, averaged over a round, may
    # drift slowly (the two clocks), but jumps by 1 from one round to the
    # next if a sample is missing (0.1 at most in a good capture).
    at = change.astype(np.float64)
    step = steps[1:]
    count = np.cumsum(np.concatenate(([0], np.diff(step) % STEPS)))
    rounds = (count + step[0]) // STEPS
    per_round = np.polyfit(count, at, 1)[0] * STEPS
    left = at - rounds * per_round
    place = np.zeros(STEPS)
    times = np.zeros(STEPS)
    np.add.at(place, step, left)
    np.add.at(times, step, 1)
    left -= (place / np.maximum(times, 1))[step]
    smooth = np.convolve(left, np.ones(STEPS) / STEPS, mode="valid")
    if len(smooth) > STEPS:
        jump = float(np.abs(smooth[STEPS:] - smooth[:-STEPS]).max())
        if jump > 0.5:
            where = int(np.argmax(np.abs(smooth[STEPS:] - smooth[:-STEPS]))) + STEPS
            problems.append("the rhythm shifts by %.2f samples near sample %d: "
                            "a sample lost or doubled" % (jump, change[where]))
    return len(change), problems


def holds(trigger, before, at):
    """Whether the step from sample before to sample at meets the trigger"""
    for part in trigger.split(","):
        bit, cond = 1 << int(part[:-1]), part[-1]
        was, now = bool(before & bit), bool(at & bit)
        if not {"h": now, "l": not now, "r": now and not was,
                "f": was and not now}[cond]:
            return False
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5027)
    parser.add_argument("--quick", action="store_true",
                        help="leave out the long captures")
    args = parser.parse_args()

    server = Server(args.host, args.port)
    print("Analyzer: %s (%s)" % (server.hello["model"]["name"], server.hello["source"]))
    failures = []

    def report(ok, text, problems=()):
        print("  %-4s %s" % ("ok" if ok else "FAIL", text))
        for p in problems:
            print("         " + p)
        if not ok:
            failures.append(text)

    def integrity(rate, samples, stream):
        started = time.time()
        capture, _ = server.request("capture", rate=rate, samples=samples,
                                    channels=CHANNELS, stream=stream)
        n = capture["capture"]["samples"]
        took = time.time() - started
        changes, problems = check_sequence(server.samples(0, n))
        if n != samples:
            problems.insert(0, "%d samples of %d" % (n, samples))
        report(not problems, "%3g MHz, %4g M samples (%.1f s): %d steps, each the next, "
               "in a steady rhythm" % (rate / 1e6, n / 1e6, took, changes), problems)

    print("Into the analyzer's memory")
    for rate, samples in ((1e6, 4e6), (10e6, 4e6), (50e6, 4e6), (100e6, 4e6),
                          (200e6, 4e6)) + (() if args.quick else ((200e6, 100e6),)):
        integrity(rate, int(samples), False)

    print("Streamed")
    for rate, samples in ((1e6, 2e6), (5e6, 4e6), (10e6, 4e6), (20e6, 4e6)) \
            + (() if args.quick else ((20e6, 100e6),)):
        integrity(rate, int(samples), True)

    print("Triggers (10 MHz, 1 M samples)")
    rate, samples = 10e6, 1_000_000
    period = 0.0035 * rate          # the whole sequence, a little over
    cases = [("0r", 10), ("0f", 10), ("8r", 10), ("8f", 50), ("7h", 10), ("7l", 10),
             ("0r,8h", 10), ("0f,7l,8h", 10), ("3r,0l,1l,2h", 10),
             ("8r", 0), ("8r", 50), ("8r", 90), ("4f,8l", 90)]
    for trigger, pre in cases:
        capture, _ = server.request("capture", rate=rate, samples=samples,
                                    channels=CHANNELS, trigger=trigger, pre=pre,
                                    timeout=5)
        t = capture["capture"]["trigger_sample"]
        problems = []
        if t is None:
            problems.append("did not trigger")
        else:
            pair = server.samples(max(0, t - 1), t + 1)
            if t == 0 or not holds(trigger, int(pair[0]), int(pair[-1])):
                problems.append("the condition is not met at sample %d (%03x -> %03x)"
                                % (t, int(pair[0]), int(pair[-1])))
            wanted = samples * pre / 100
            if not wanted - 0.03 * samples - period <= t <= wanted + period:
                problems.append("trigger at %d, wanted near %d" % (t, wanted))
        report(not problems, "%-12s %2d %% before: triggered at sample %s"
               % (trigger, pre, t), problems)

    # In this Gray code D2 is always high when D3 rises: this cannot happen
    capture, _ = server.request("capture", rate=rate, samples=100_000,
                                channels=CHANNELS, trigger="3r,2l", timeout=1)
    t = capture["capture"]["trigger_sample"]
    report(t is None, "3r,2l        cannot happen: %s"
           % ("no trigger, the capture ends at its timeout" if t is None
              else "triggered at %d" % t))

    print()
    if failures:
        print("%d check(s) failed" % len(failures))
        return 1
    print("All checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
