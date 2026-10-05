# Test signals on an Arduino Uno

`logic_demo.c` makes known signals on nine pins at once: UART, I2C and
SPI traffic and two square waves. They are the same signals, on the same
analyzer channels, as `logicbridge-server --sim` makes, so you know what
the decoders should find. `check.py` checks that they do, and `setups/`
has GUI setups that show each protocol. Two more programs and three more
scripts test the analyzer itself on the same wiring: every sample of a
capture, the trigger, a rare pulse, and the decoders' settings (see
*More tests on the same wiring*); `check_stop.py` and `bursts.c` with
`check_segments.py` try captures that start and stop on conditions, once
and as segments over a long time, and `check_match.py` triggers on
decoded data; `protocols.c` adds 1-Wire, CAN and WS2812; and `pwm_demo.c` shows PWM as motor
drivers, DACs and servos use it (see *PWM*).

![All three buses in one round of the program](../../docs/images/arduino-overview.png)

*One round of the program, 4 ms, triggered where SPI's chip select (D7)
falls: the UART message, then SPI, then the I2C write and read. The
decoders run on their channels; bytes too narrow to label show as boxes.*

## Wiring

![The Uno's pins wired to the analyzer's channels](../../docs/images/arduino-wiring.svg)

| Analyzer | Uno pin | Signal                                              |
|----------|---------|-----------------------------------------------------|
| CH0      | D9      | 1 kHz square wave, 50 %                             |
| CH1      | D1 (TX) | UART 115200 8N1: "Hello from Arduino!" CR LF        |
| CH2      | A5      | I2C SCL, about 75 kHz                               |
| CH3      | A4      | I2C SDA: write 00 AF to 3Ch, read 12 34 from 48h    |
| CH4      | D13     | SPI SCK, about 330 kHz, mode 0                      |
| CH5      | D11     | SPI MOSI: 9F 00 00 00                               |
| CH6      | D12     | SPI MISO: FF EF 40 18                               |
| CH7      | D10     | SPI CS, active low                                  |
| CH8      | D3      | 10 kHz, 25 % high                                   |
| GND      | GND     |                                                     |

And on the Uno a jumper from **D8 to D12**: there is no SPI device, so
the Uno makes the device's answer on D8, and the jumper takes it to MISO.

Take any other wire off the analyzer's inputs first, such as a PWM
loopback to CH0: two outputs on one wire drive against each other. The
Uno's signals swing 0 .. 5 V; the default threshold of 1.6 V suits them.

## Building and flashing

```
make                            # all the programs
make flash PORT=/dev/ttyACM0    # upload logic_demo
```

Needs `gcc-avr`, `avr-libc` and `avrdude`.

## Checking everything at once

`check.py` captures through the server, measures, decodes all three
buses and compares every item with what the program sends:

```
$ bin/logicbridge-server &
$ python3 examples/arduino/check.py
Analyzer: LA2016 (usb), made 2025-05
Captured 2000000 samples at 20 MHz, triggered on D7 (CS) falling at sample 405355

Square waves
  ok   D0 (Uno D9): 999.05 Hz, 50.0 % high  (want 1000 Hz, 50 %)
  ok   D8 (Uno D3): 9990.48 Hz, 25.0 % high  (want 10000 Hz, 25 %)
UART on D1, 115200 baud
  ok   609 bytes, 29 complete messages 'Hello from Arduino!\r\n', 0 errors
       shortest pulse 8.50 us: 117647 baud (the Uno's 115200 is really 117647)
I2C, SCL on D2, SDA on D3
  ok   30 rounds of: S W 3C 00 AF P S R 48 12 34 NAK P
SPI, clock on D4, chip select on D7
  ok   MOSI on D5: 116 words, all 9F 00 00 00
  ok   MISO on D6: 116 words, all FF EF 40 18
       clock: 0.55 us high, 2.40 us low, 333 kHz

All checks passed
```

The same capture from the command line, without the server, with a
summary of every channel:

```
$ bin/la-cli capture -r 10M -n 1M -c 0-8 --trigger 7f --pre 30 -o uno.vcd
Capturing 1000000 samples of 9 channels at 10.000 MHz, threshold 1.60 V
Got 1000000 samples in 0.12 s, trigger at sample 304936
Ch  high%   rising   freq           period min .. max
D0  50.0    100      999.048 Hz     1.001 ms .. 1.001 ms
D1  72.3    1886     19.108 kHz     17.000 us .. 1.658 ms
D2  84.9    1680     16.882 kHz     11.200 us .. 2.594 ms
D3  84.2    420      4.213 kHz      19.300 us .. 2.600 ms
D4  0.5     938      9.494 kHz      3.000 us .. 3.240 ms
D5  0.9     58       598.327 Hz     19.500 us .. 3.383 ms
D6  98.0    118      1.186 kHz      18.000 us .. 3.304 ms
D7  95.0    30       293.977 Hz     3.401 ms .. 3.402 ms
D8  25.0    1000     9.990 kHz      100.000 us .. 100.100 us
Wrote uno.vcd
```

## In the GUI

Each setup in `setups/` has the capture settings, the trigger (D7
falling), all four decoders and a view; load one from the File menu, or
start with it:

```
./logicbridge.sh --setup examples/arduino/setups/uart.json
```

and press **Run** (or Space). The view is kept relative to the trigger, so each
capture shows the same part of the program.

### UART (`setups/uart.json`)

![UART decoded as text](../../docs/images/arduino-uart.png)

The message, decoded as text ("Decoded values: ascii"), over the channel
and in the table below. Each byte's box covers its start bit to its stop
bit. The Uno sends 2.1 % fast: 16 MHz
cannot be divided to 115200 exactly, so it sends 117647 baud; place the
cursors (click, shift-click) on one bit to see 8.5 µs rather than 8.68.

### SPI (`setups/spi.json`)

![SPI MOSI and MISO decoded](../../docs/images/arduino-spi.png)

One transfer, starting at the trigger where chip select (D7) falls: 9F
00 00 00 out on MOSI (D5), FF EF 40 18 back on MISO (D6). The decoders on
D5 and D6 each have D4 as clock and D7 as chip select. The clock is made
in software and uneven (0.55 µs high, 2.4 µs low); the decoders find the
words from the chip select, and without one from the clock period, so
the unevenness does not matter.

### I2C (`setups/i2c.json`)

![I2C write and read decoded](../../docs/images/arduino-i2c.png)

A write of 00 AF to 3Ch, then a read of 12 34 from 48h. The dots are the
start (S) and stop (P) conditions. The last byte read is not
acknowledged (NAK): that is how the master ends a read. The Uno plays
both parts, with nothing on the bus: it acknowledges as the device, and
sends the bytes read.

## More tests on the same wiring

Five more checks use the wiring as it is; each prints what it found and
ends with "All checks passed".

### Every sample, once, in order (`gray_counter.c`, `check_gray.py`)

```
make flash-gray_counter
python3 check_gray.py
```

The Uno counts in Gray code on D0 .. D8, a step every 6.5 µs, exactly
the same every time round its 512 steps. One bit changes at a time, so
every change in a capture must be the next step; and the changes must
keep the counter's steady rhythm from the first sample to the last, so a
single sample lost or doubled anywhere, which shifts all that follows by
one, shows (the script was tried on captures with one sample taken out).

```
Into the analyzer's memory
  ok     1 MHz,    4 M samples (4.1 s): 608908 steps, each the next, in a steady rhythm
  ok   200 MHz,  100 M samples (0.8 s): 76113 steps, each the next, in a steady rhythm
Streamed
  ok    20 MHz,  100 M samples (5.4 s): 761134 steps, each the next, in a steady rhythm
Triggers (10 MHz, 1 M samples)
  ok   0r,8h        10 % before: triggered at sample 100113
  ok   3r,0l,1l,2h  10 % before: triggered at sample 100048
  ok   8r           90 % before: triggered at sample 899972
  ok   3r,2l        cannot happen: no trigger, the capture ends at its timeout
```

(some of its 25 lines). It checks captures into the memory at 1 to 200
MHz and streams at 1 to 20 MHz, and then the trigger: 13 conditions of
edges and levels, with 0 to 90 % of the samples before the trigger, each
checked to be met at the very sample the analyzer reports, and one that
the Gray code never meets. `make flash-gray_counter DEFS="-DSTEP_US=0"`
counts as fast as the Uno can, a step every 1.6 µs.

### A rare pulse (`pulse.c`, `check_pulse.py`)

```
make flash-pulse
python3 check_pulse.py
```

D0 is low, and once a second high for one clock cycle of the Uno, 62.5
ns. The analyzer triggers on it at 200 MHz and shows it 65 ns wide (13
samples); conditions with the levels of D7 and D8 trigger or not as they
should; and two seconds at 100 MHz, 200 million samples of almost
nothing, come back in three seconds with both pulses, 1.000950 s apart
(the Uno's crystal is 0.095 % slow, as its 999.05 Hz square wave says
too).

### The decoders' settings (`bench.py`)

```
python3 bench.py
```

builds `logic_demo.c` with one option after another (listed at its top),
flashes the Uno, captures, decodes with the matching settings and checks
every item; it takes about three minutes and leaves the Uno running the
plain program.

| Protocol | Tried                                                       |
|----------|-------------------------------------------------------------|
| UART     | 9600, 57600, 115200, 250000, 500000 baud and 1 Mbaud; 7 and 8 bits; even and odd parity (and read with the wrong one: every byte in error); 2 stop bits |
| SPI      | modes 0 to 3, with chip select and without; lowest bit first (and read the other way: the bytes mirrored); 16-bit words; the Uno's SPI hardware at 8 MHz, captured at 200 MHz |
| I2C      | the write and the read; an address nobody acknowledges; a repeated start |

### Start and stop (`check_stop.py`, `setups/stop.json`)

```
python3 check_stop.py
./logicbridge.sh --setup setups/stop.json        # and Run
```

With `logic_demo` running: a capture that starts on a trigger and ends
on a stop condition, both on SPI's chip select (D7), which is low for
each transfer.

![From chip select falling to rising: one transfer](../../docs/images/arduino-stop.png)

*Trigger on CS falling (T), stop on CS rising (Stop): the capture is one
transfer, 127.9 µs, 9F 00 00 00 out and FF EF 40 18 back. The two
symbols on CS's label are the trigger (red) and the stop (orange).*

```
From chip select falling to rising: one SPI transfer
  ok    20 MHz: stopped 127.9 us after the trigger, D7 low all through; MOSI 9F 00 00 00, MISO FF EF 40 18; 116563 samples kept
  ok   200 MHz: stopped 127.9 us after the trigger, D7 low all through; MOSI 9F 00 00 00, MISO FF EF 40 18; 135427 samples kept
From chip select rising to falling: the gap between two transfers
  ok   3.23 ms: I2C S W 3C 00 AF P S R 48 12 34 NAK P; 0 SPI words
An edge and a level: the first clock edge while chip select is low
  ok   stopped at the first rise of D4, 2.31 us after the trigger
A stream ends where its stop condition comes
  ok   asked for 10 s at 10 MHz: ended after 0.2 s with 34833 samples, D7 falling at 31666

All checks passed
```

The other way round, CS rising to falling, is the gap between two
transfers: 3.23 ms, with the I2C round in it and no SPI. A stop of D4
rising while D7 is low ends at the first clock edge of a transfer, 2.31
µs after chip select falls. And a stream asked for 10 s ends after 0.2 s,
at the first transfer: streams are watched as they arrive, and halted at
the stop.

### Segments (`bursts.c`, `check_segments.py`, `setups/segments.json`)

```
make flash-bursts
python3 check_segments.py
./logicbridge.sh --setup setups/segments.json    # and Run
```

`bursts.c` raises D13 (analyzer D4) around a burst of three UART bytes
on D1: A5, the burst's number N, and its complement; then it waits a
time that depends on N, 1 to 12 ms. A gated capture (Segments) streams
and keeps only the bursts, from D4 rising to falling with 100 µs on
either side, about 7 % of the stream.

![The bursts, each a segment, with the time left out between them](../../docs/images/arduino-segments.png)

*Each burst a segment: A5, N, ~N decoded on TX, and over each join the
time that was left out, the Uno's wait for that N.*

`check_segments.py` checks that every burst is there and decodes, and
that the time the server gives each segment is right: from one burst to
the next is the burst, the wait for N, and the same 26.6 µs of the
Uno's own, every time, to within a sample or two:

```
2 MHz, 5 s, D4 rising to falling
  ok   740 segments in 5.00 s of stream: 677623 of 10002420 samples kept (6.8 %)
  ok   every burst decoded, A5 N ~N, numbered 112 .. 82, none missing
  ok   a margin of 200 samples (100 us) before and after each
  ok   segment times: the Uno's 26.64 us and 0.172 % slow, within 0.63 us for all 739
20 MHz, 3 s, D4 rising to falling
  ok   427 segments in 2.88 s of stream: 3906171 of 57671599 samples kept (6.8 %)
  ok   every burst decoded, A5 N ~N, numbered 181 .. 94, none missing
  ok   a margin of 2000 samples (100 us) before and after each
  ok   segment times: the Uno's 26.62 us and 0.173 % slow, within 0.29 us for all 426
100 MHz, 2 s, D4 rising to falling
  ok   281 segments in 1.90 s of stream: 12851592 of 189792000 samples kept (6.8 %)
  ok   every burst decoded, A5 N ~N, numbered 127 .. 150, none missing
  ok   a margin of 10000 samples (100 us) before and after each
  ok   segment times: the Uno's 26.63 us and 0.173 % slow, within 0.31 us for all 280
At every rate
  ok   the same Uno: 26.64, 26.62, 26.63 us, 0.172, 0.173, 0.173 %

All checks passed
```

![The table of segments: each burst's start, length and the gap before it](../../docs/images/manual-segments.png)

*Beside the decoded bytes, the table of segments: every burst 257 µs
long, and the gaps the Uno's program chose; choosing a row shows that
burst. File, Save segments as CSV writes it for a spreadsheet:*

```
segment,first_sample,last_sample,start_sample,stop_sample,start_s,length_s,gap_s
1,0,913,200,713,0.000000000,0.000256500,
2,914,1829,1114,1629,0.001786000,0.000257500,0.001529500
3,1830,2744,2030,2544,0.010585000,0.000257000,0.008541500
4,2745,3660,2945,3460,0.014875500,0.000257500,0.004033500
5,3661,4577,3861,4377,0.026178500,0.000258000,0.011045500
```

(0.173 % slow: the Uno's crystal, 0.095 %, and a few cycles in each of
its waiting loops.) A minute at 2 MHz, 120 million samples of stream,
kept 8870 segments in 8 million samples, every burst decoded and none
missing. Afterwards `make flash` puts `logic_demo` back.

### Triggering on decoded data (`check_match.py`, `setups/match.json`)

```
python3 check_match.py
./logicbridge.sh --setup setups/match.json       # and Run
```

With `logic_demo` running: captures that start where a decoder finds
given values. The analyzer streams, the server decodes as the samples
come, and the trigger is the first sample of the first value.

![Triggered where the UART says "Arduino"](../../docs/images/arduino-match.png)

*Triggered on the UART's "Arduino" (the label shows `=Arduino`): T at
the start bit of the A, with 10 % of the capture before it.*

```
UART on D1: "Arduino"
  ok    2 MHz, 10 % before: triggered at sample 100000 of 1000000, b'Arduino' from there, after 0.8 s
  ok   20 MHz, 10 % before: triggered at sample 100000 of 1000000, b'Arduino' from there, after 0.2 s
  ok   20 MHz, 50 % before: triggered at sample 500000 of 1000000, b'Arduino' from there, after 0.3 s
SPI MISO on D6: EF 40
  ok   triggered at sample 200000: EF 40 from there
I2C on D2, D3: a read of 12 from 48h
  ok   triggered at sample 200000: address 48, then 12
Values that never come
  ok   no trigger; ended after 1.8 s (1.5 asked) with the newest 1000000 samples

All checks passed
```

## 1-Wire, CAN and WS2812 (`protocols.c`, `check_protocols.py`)

```
make flash-protocols
./logicbridge.sh --setup setups/protocols.json   # and Run
python3 check_protocols.py                       # flashes and checks by itself
```

Three more buses, made in software on the same wiring:

| Analyzer | Uno pin | Signal |
|----------|---------|--------|
| D0       | D9      | 1-Wire: the Uno as master and as a DS18B20 sensor: reset and presence, Skip ROM (CC), Read Scratchpad (BE), nine bytes (25.0625 degrees, and the CRC); reset, Read ROM (33), the ROM code and its CRC |
| D7       | D10     | eight WS2812 LEDs at 800 kHz, a palette turned by one LED each frame |
| D8       | D3      | CAN at 125 kbit/s, as on a controller's TX pin: identifier 0C1h with N, ~N, CA, FE (N counting); extended 18DAF110h with 02 01 0C; remote 7DFh. Every sixteenth 0C1h frame has a wrong CRC on purpose, and is not acknowledged |

![1-Wire: reset and presence, CC, BE and the scratchpad](../../docs/images/arduino-onewire.png)

![WS2812: eight LEDs, each drawn in its colour](../../docs/images/arduino-ws2812.png)

![CAN: identifier 0C1h, N A9 and ~N 56, CA FE, the CRC and the acknowledge](../../docs/images/arduino-can.png)

`check_protocols.py` compares every item at 20 and at 8 MHz:

```
20 MHz, 0.50 s
  ok   1-Wire on D0: 43 transactions, each a reset with presence, then CC BE and the scratchpad (25.0625 degrees), or 33 and the ROM code, CRCs right
  ok   WS2812 on D7: 22 frames of 8 LEDs, the palette turned by one each time
  ok   CAN on D8: 68 frames, standard 0C1 counting 110 .. 132, extended 18DAF110, remote 7DF; 2 wrong CRC found, as sent; 0 frames wrong
8 MHz, 0.50 s
  ok   1-Wire on D0: 43 transactions, each a reset with presence, then CC BE and the scratchpad (25.0625 degrees), or 33 and the ROM code, CRCs right
  ok   WS2812 on D7: 20 frames of 8 LEDs, the palette turned by one each time
  ok   CAN on D8: 62 frames, standard 0C1 counting 136 .. 156, extended 18DAF110, remote 7DF; 1 wrong CRC found, as sent; 0 frames wrong
  ok   the CRC errors sent on purpose were seen

All checks passed
```

The WS2812 timing is counted in clock cycles: the Uno's highs measure 0.35
µs for a 0 and 0.9 µs for a 1, either side of the decoder's 0.6 µs.

## PWM (`pwm_demo.c`, `check_pwm.py`)

```
make flash-pwm_demo
./logicbridge.sh --setup setups/pwm.json         # and Run
python3 check_pwm.py                             # flashes and checks by itself
```

Three things PWM is used for, made by the Uno's timers on the same
wiring:

| Analyzer | Uno pin | Signal |
|----------|---------|--------|
| D0, D7   | D9, D10 | a half bridge's high and low side, as a motor driver or a switching supply needs them: 20 kHz, never on together, 500 ns of dead time at every switch; the duty cycle ramps 10 % .. 90 % and back, a motor speeding up and slowing down |
| D5, D8   | D11, D3 | a PWM "DAC": 62.5 kHz, the duty cycle following a sine (D5) and a cosine (D8), a new step every period, 256 steps: a 244 Hz sine behind an RC filter |
| D4       | D13     | high during the sine's first half, to trigger on |

`make flash-pwm_demo DEFS=-DSERVO` turns D9 and D10 into two hobby servos'
signals instead: 50 Hz, a pulse of 1.0 .. 2.0 ms for the position; D0
sweeps from end to end in 10 µs steps, D7 stays in the middle at 1.5 ms.

![The bridge, the sine and the cosine, triggered at the sine's start](../../docs/images/arduino-pwm.png)

*Triggered where the sine starts (D4). The bridge's two sides take turns,
the sine's pulses are half the period wide at its start (128 of 256),
the cosine's almost all of it (its top). Pointing at HIGH reads its duty
cycle.*

![The dead time between the high side turning off and the low side on](../../docs/images/arduino-pwm-dead-time.png)

*Zoomed to one switch, with the cursors on the two edges: the high side
turns off, and 500 ns later the low side on (8 clock cycles of the Uno).
Zero dead time would short the supply through the bridge for an
instant; this is the measurement that shows it is there.*

`check_pwm.py` flashes both versions and checks them, and at the end
puts `logic_demo` back:

```
Half bridge: D0 high side, D7 low side
  ok   19981.1 Hz (want 20 kHz)
  ok   both on together: 0 samples of 1000000
  ok   dead time at 400 switches: 490 .. 510 ns (want 500 ns)
  ok   duty cycle over 8 s: 10.8 .. 89.2 %, changing 25.0 %/s (want 10 .. 90, 25 %/s)
PWM DAC: a sine on D5, a cosine on D8, D4 at the sine's start
  ok   sine: 591 pulses read back as values 8 .. 248, the table 2.3 times over, from step 0 at the mark; 0 wrong
  ok   cosine: 592 pulses read back as values 8 .. 248, the table 2.3 times over, from step 64 at the mark; 0 wrong
  ok   the sine's frequency: 243.91 Hz (want 62.5 kHz / 256 = 244.14 Hz)
Servos (pwm_demo -DSERVO): D0 sweeping, D7 in the middle
  ok   frame 20.019 ms (want 20 ms)
  ok   D7: 250 pulses of 1501 .. 1502 us (want 1500)
  ok   D0: 250 pulses, 1001 .. 2002 us, each 9 .. 11 us from the one before (want 1000 .. 2000, steps of 10)

All checks passed
```

The DAC check is the strictest: at 200 MHz each pulse's width, in the
Uno's clock cycles, gives back the exact value the program wrote, so
the whole sine table comes back, every step in its place, from the step
the D4 mark says. `--plot FILE.png` draws what was read back:

![Read back: the sine and cosine from the pulse widths, the bridge's duty cycle ramp, the servo positions](../../docs/images/arduino-pwm-read-back.png)

The Uno's crystal is 0.095 % slow, and it shows everywhere: 19981 Hz for
20 kHz, 1501 µs for 1500, a frame of 20.019 ms.

## Decoding in the GUI yourself

Right-click a channel's label for its menu, and choose **Decode as**:

| Channel | Decode as | Settings                                  |
|---------|-----------|-------------------------------------------|
| D1      | UART      | 115200 baud                               |
| D3      | I2C       | SCL: D2                                   |
| D5      | SPI       | MOSI, clock D4, chip select D7            |
| D6      | SPI       | MISO, clock D4, chip select D7            |

The same menu sets the channel's trigger ("Trigger on falling edge" on
D7 starts each capture at an SPI transfer) and its name. In the table of
decoded data, Find `Arduino` shows where the UART says so, and `9F 00`
the start of every SPI transfer.
