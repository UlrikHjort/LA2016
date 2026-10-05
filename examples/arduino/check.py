#!/usr/bin/env python3
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Check the analyzer and the decoders against the Uno's logic_demo.c.

    bin/logicbridge-server &
    python3 examples/arduino/check.py [--host HOST] [--port 5027]

Captures the Uno's signals through logicbridge-server, measures the
square waves, decodes UART, I2C and SPI, and checks every decoded item
against what the program sends (see README.md for the wiring).  Prints a
report; the exit status is 0 if everything is as it should be.
"""

import argparse
import json
import socket
import sys

UART_TEXT = "Hello from Arduino!\r\n"
I2C_ROUND = ["S", "W 3C", "00", "AF", "P", "S", "R 48", "12", "34 NAK", "P"]
MOSI = [0x9F, 0x00, 0x00, 0x00]
MISO = [0xFF, 0xEF, 0x40, 0x18]


class Server:
    def __init__(self, host, port):
        self.sock = socket.create_connection((host, port), timeout=60)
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
            message, _ = self.receive()
            if "event" in message:
                continue
            if not message["ok"]:
                raise RuntimeError("%s: %s" % (cmd, message["error"]))
            return message


def i2c_text(item):
    if item["k"] in ("start", "stop"):
        return "S" if item["k"] == "start" else "P"
    text = "%02X" % item["v"]
    if item["k"] == "address":
        text = ("R " if item["rw"] == "r" else "W ") + text
    if not item["ack"]:
        text += " NAK"
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=5027)
    args = parser.parse_args()

    server = Server(args.host, args.port)
    model = server.hello["model"]
    print("Analyzer: %s (%s), made %s" % (model["name"], server.hello["source"],
                                          model["made"]))
    capture = server.request("capture", rate=20e6, samples=2_000_000,
                             channels=0x1FF, trigger="7f", pre=20)["capture"]
    print("Captured %d samples at %.0f MHz, triggered on D7 (CS) falling "
          "at sample %d\n" % (capture["samples"], capture["rate"] / 1e6,
                              capture["trigger_sample"]))
    failures = []

    def check(ok, what):
        print("  %-4s %s" % ("ok" if ok else "FAIL", what))
        if not ok:
            failures.append(what)

    print("Square waves")
    for ch, pin, freq, duty in ((0, "D9", 1000.0, 50.0), (8, "D3", 10000.0, 25.0)):
        m = server.request("measure", ch=ch)
        check(m["freq"] is not None and abs(m["freq"] / freq - 1) < 0.01
              and abs(m["duty"] - duty) < 1,
              "D%d (Uno %s): %.2f Hz, %.1f %% high  (want %g Hz, %g %%)"
              % (ch, pin, m["freq"] or 0, m["duty"], freq, duty))

    print("UART on D1, 115200 baud")
    uart = server.request("decode", protocol="uart", ch=1, baud=115200)
    text = "".join(chr(i["v"]) for i in uart["items"])
    messages = text.count(UART_TEXT)
    errors = sum("err" in i for i in uart["items"])
    check(messages > 0 and errors == 0,
          "%d bytes, %d complete messages %r, %d errors"
          % (len(uart["items"]), messages, UART_TEXT, errors))
    bit = server.request("measure", ch=1)["high_min"]
    print("       shortest pulse %.2f us: %.0f baud (the Uno's 115200 is "
          "really 117647)" % (bit * 1e6, 1 / bit))

    print("I2C, SCL on D2, SDA on D3")
    i2c = server.request("decode", protocol="i2c", scl=2, sda=3)["items"]
    words = [i2c_text(i) for i in i2c]
    # The capture may start in the middle of a round: decoding then
    # starts at the next start condition, which may be the read's.  Check
    # from the first write on, whole rounds only.
    first = next((k for k in range(len(words) - 1)
                  if words[k:k + 2] == I2C_ROUND[:2]), len(words))
    whole = (len(words) - first) // len(I2C_ROUND)
    rounds = sum(1 for n in range(whole)
                 if words[first + n * len(I2C_ROUND):
                          first + (n + 1) * len(I2C_ROUND)] == I2C_ROUND)
    check(whole > 0 and rounds == whole,
          "%d rounds of: %s" % (rounds, " ".join(I2C_ROUND)))

    print("SPI, clock on D4, chip select on D7")
    for ch, name, want in ((5, "MOSI", MOSI), (6, "MISO", MISO)):
        spi = server.request("decode", protocol="spi", clk=4, data=ch, cs=7)
        values = [i["v"] for i in spi["items"]]
        good = len(values) >= 4 and values == want * (len(values) // 4)
        check(good, "%s on D%d: %d words, all %s" % (
            name, ch, len(values), " ".join("%02X" % v for v in want)))
    clock = server.request("measure", ch=4)
    print("       clock: %.2f us high, %.2f us low, %.0f kHz"
          % (clock["high_min"] * 1e6, clock["low_min"] * 1e6,
             1e-3 / clock["period_min"]))

    print()
    if failures:
        print("%d check(s) failed" % len(failures))
        return 1
    print("All checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
