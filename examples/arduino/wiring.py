#!/usr/bin/env python3
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Draws the wiring of the Uno and the analyzer, docs/images/arduino-wiring.svg:

    python3 examples/arduino/wiring.py
"""

import os

# Uno pin, analyzer channel (None: not to the analyzer), wire colour, its
# name, signal
ROWS = [
    ("D9",      "CH0", "#222222", "black",  "1 kHz square wave"),
    ("D1 (TX)", "CH1", "#8b5a2b", "brown",  "UART TX, 115200 baud"),
    ("A5",      "CH2", "#d62828", "red",    "I2C SCL"),
    ("A4",      "CH3", "#f08c00", "orange", "I2C SDA"),
    ("D13",     "CH4", "#e0c000", "yellow", "SPI SCK"),
    ("D11",     "CH5", "#2f9e44", "green",  "SPI MOSI"),
    ("D12",     "CH6", "#1c6fd6", "blue",   "SPI MISO"),
    ("D8",      None,  "#555555", "",       ""),
    ("D10",     "CH7", "#9c4fd6", "violet", "SPI CS"),
    ("D3",      "CH8", "#8a8a8a", "grey",   "10 kHz, 25 % high"),
    ("GND",     "GND", "#222222", "black",  "ground"),
]

W, TOP, STEP = 880, 100, 40
UNO = (60, 250)          # the boxes' left and right edges
LA = (630, 820)
STUB = 26                # a pin's length
H = TOP + STEP * len(ROWS) + 90

out = []
add = out.append
add(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" '
    'font-family="DejaVu Sans, Verdana, sans-serif" font-size="13">')
add(f'<rect width="{W}" height="{H}" fill="#ffffff"/>')


def box(x0, x1, title, subtitle):
    y0, y1 = TOP - 50, TOP + STEP * len(ROWS) - 10
    add(f'<rect x="{x0}" y="{y0}" width="{x1 - x0}" height="{y1 - y0}" rx="6" '
        'fill="#f4f6f8" stroke="#222" stroke-width="2"/>')
    add(f'<text x="{(x0 + x1) / 2}" y="{y0 + 22}" text-anchor="middle" font-size="16" '
        f'font-weight="bold">{title}</text>')
    add(f'<text x="{(x0 + x1) / 2}" y="{y0 + 38}" text-anchor="middle" fill="#666" '
        f'font-size="11">{subtitle}</text>')
    # The USB cable, down to the PC
    x = (x0 + x1) / 2
    add(f'<rect x="{x - 14}" y="{y1 - 6}" width="28" height="12" fill="#ccc" stroke="#222"/>')
    add(f'<line x1="{x}" y1="{y1 + 6}" x2="{x}" y2="{y1 + 40}" stroke="#222" stroke-width="3"/>')
    add(f'<text x="{x}" y="{y1 + 58}" text-anchor="middle" fill="#444">USB to the PC</text>')


box(*UNO, "Arduino Uno", "logic_demo")
box(*LA, "Kingst LA2016", "logic analyzer")

x0, x1 = UNO[1] + STUB, LA[0] - STUB
for i, (pin, ch, colour, name, signal) in enumerate(ROWS):
    y = TOP + STEP * i
    # The Uno's pin
    add(f'<line x1="{UNO[1]}" y1="{y}" x2="{x0}" y2="{y}" stroke="#222" stroke-width="2"/>')
    add(f'<text x="{UNO[1] - 10}" y="{y + 5}" text-anchor="end" font-weight="bold">{pin}</text>')
    if ch is None:
        continue
    # The analyzer's pin, and the wire in its own colour
    add(f'<line x1="{x1}" y1="{y}" x2="{LA[0]}" y2="{y}" stroke="#222" stroke-width="2"/>')
    add(f'<text x="{LA[0] + 10}" y="{y + 5}" font-weight="bold">{ch}</text>')
    add(f'<text x="{LA[0] + 52}" y="{y + 5}" fill="#666" font-size="11">{name} wire</text>')
    add(f'<line x1="{x0}" y1="{y}" x2="{x1}" y2="{y}" stroke="{colour}" stroke-width="3.5" '
        'stroke-linecap="round"/>')
    add(f'<circle cx="{x0}" cy="{y}" r="3.5" fill="#fff" stroke="#222" stroke-width="1.5"/>')
    add(f'<circle cx="{x1}" cy="{y}" r="3.5" fill="#fff" stroke="#222" stroke-width="1.5"/>')
    add(f'<text x="{(x0 + x1) / 2 + 30}" y="{y - 7}" text-anchor="middle" fill="#333" '
        f'font-size="12">{signal}</text>')

# The jumper from D8 to D12: the Uno plays the SPI device on D8
y8 = TOP + STEP * 7
y12 = TOP + STEP * 6
xj = x0 + 46
add(f'<path d="M {x0} {y8} H {xj - 8} Q {xj} {y8} {xj} {y8 - 8} V {y12}" fill="none" '
    'stroke="#555" stroke-width="3.5" stroke-linecap="round" stroke-dasharray="7 5"/>')
add(f'<circle cx="{x0}" cy="{y8}" r="3.5" fill="#fff" stroke="#222" stroke-width="1.5"/>')
add(f'<circle cx="{xj}" cy="{y12}" r="4.5" fill="#222"/>')
add(f'<text x="{xj + 12}" y="{y8 + 5}" fill="#333" font-size="12">'
    'jumper D8 to D12: the SPI device\'s answer</text>')

# The ground symbol at the ground wire
yg = TOP + STEP * 10
xg = (x0 + x1) / 2 - 90
add(f'<line x1="{xg}" y1="{yg}" x2="{xg}" y2="{yg + 14}" stroke="#222" stroke-width="2"/>')
for k, half in enumerate((11, 7, 3)):
    add(f'<line x1="{xg - half}" y1="{yg + 14 + 4 * k}" x2="{xg + half}" y2="{yg + 14 + 4 * k}" '
        'stroke="#222" stroke-width="2"/>')
add(f'<circle cx="{xg}" cy="{yg}" r="4" fill="#222"/>')

add(f'<text x="{W / 2}" y="28" text-anchor="middle" font-size="17" font-weight="bold">'
    'Test signals: an Arduino Uno on the logic analyzer</text>')
add('</svg>')

here = os.path.dirname(os.path.abspath(__file__))
path = os.path.join(here, "../../docs/images/arduino-wiring.svg")
with open(path, "w", encoding="utf-8") as f:
    f.write("\n".join(out) + "\n")
print("Wrote", os.path.normpath(path))
