# User manual

LogicBridge is software for Kingst logic analyzers on Linux: a graphical
front end, the same interface in a browser, a command line tool and
scripting, all working through one server, `logicbridge-server`, which
owns the analyzer.

Everything here was developed and tested with a Kingst LA2016 (16
channels, 200 MHz, sold also as an InnoMaker "LA1010"). The screenshots
show an Arduino Uno running the test program in `examples/arduino`, or
the server's simulated analyzer, which makes the same signals.

![The main window](images/manual-main.png)

## Contents

1. [Getting started](#1-getting-started)
2. [Connecting the analyzer](#2-connecting-the-analyzer)
3. [The main window](#3-the-main-window)
4. [Capturing](#4-capturing)
5. [Channels and names](#5-channels-and-names)
6. [Triggers, and stopping](#6-triggers-and-stopping)
7. [Looking around](#7-looking-around)
8. [Measuring: cursors and pulses](#8-measuring-cursors-and-pulses)
9. [Decoding: UART, I2C, SPI, I2S, 1-Wire, CAN, WS2812](#9-decoding-uart-i2c-spi-i2s-1-wire-can-ws2812)
10. [The PWM outputs](#10-the-pwm-outputs)
11. [Files, setups and the session](#11-files-setups-and-the-session)
12. [The web interface](#12-the-web-interface)
13. [The command line: la-cli](#13-the-command-line-la-cli)
14. [Scripting in Python](#14-scripting-in-python)
15. [Several clients, and other computers](#15-several-clients-and-other-computers)
16. [Trying it without a circuit](#16-trying-it-without-a-circuit)
17. [Troubleshooting](#17-troubleshooting)

## 1. Getting started

Three things once (the README has the requirements and the details):

```
make deps-check                                 # what is missing, and how to get it
make                                            # build everything into bin/
make firmware KINGSTVIS=~/prg/KingstVIS/KingstVIS    # the analyzer's firmware
sudo make install-udev                          # the analyzer on USB without root
```

The analyzer keeps no program of its own: the host loads its firmware
every time it is plugged in. The firmware is Kingst's and does not come
with LogicBridge; `make firmware` extracts it from the Linux version of
KingstVIS, their own program, which you download from Kingst's website.
The README's *The firmware* goes through it step by step: download,
unpack, extract, check. If you use sigrok or PulseView with the analyzer
already, their copies of the files are found, and there is nothing to
do. After `install-udev`, plug the analyzer in again.

Then start the server and the GUI together:

```
./logicbridge.sh                  # the analyzer on USB
./logicbridge.sh --sim            # no analyzer: a simulated one
./logicbridge.sh --web 8080       # also the web interface, http://localhost:8080/
./logicbridge.sh --setup FILE     # start with a setup (section 11)
```

`logicbridge.sh` stops the server when you close the window. If a server
is already running, the GUI connects to that one and leaves it running.
The first start after plugging in takes a moment longer, while the
firmware loads.

The parts can also be started on their own, which is what you do for
scripts or the browser:

```
bin/logicbridge-server &          # or --sim; --web 8080 for browsers
bin/logicbridge-gui
```

Press **Run**. With nothing connected you get 16 flat lines; with `--sim`
you get the signals of section 16.

## 2. Connecting the analyzer

- **Ground first.** Connect one of the analyzer's GND wires to the
  circuit's ground. Without it the inputs float and show noise, or
  nothing.
- **CH0 .. CH15** go to the signals. The display's rows have the colours
  of the probe wires: CH0 black (drawn grey), then brown, red, orange,
  yellow, green, blue, violet, grey, white, and the same again from CH10.
  The display calls the channels D0 .. D15.
- **The threshold** decides what counts as high: an input above it is 1.
  Choose the circuit's supply under **Logic** (5 V, 3.3 V, 2.5 V, 1.8 V
  or 1.2 V CMOS: the threshold is half the supply), or type a voltage
  from -4 to 4 V. The default of 1.6 V suits 3.3 V and 5 V logic alike.
  The threshold is one for all 16 channels.
- The analyzer only listens: it does not load or drive the signals. The
  two **PWM** outputs are the exception (section 10); never wire an
  output of the analyzer to an output of the circuit.
- For signals above a few MHz keep the wires short, and give the fast
  signal a ground wire of its own next to it.

## 3. The main window

![The controls](images/manual-controls.png)

**The first row** has what a capture needs: *Run*, *Stop* and *Repeat*;
the sample *Rate* and the number of *Samples*; the *Logic* level with its
threshold voltage; the *Pre-trigger* share; *Stream*; and *Segments*
(section 6).

**The second row** has the *File* menu, *All channels*, the format of
*Decoded values* (hex, ascii, dec), *Remove decoders*, and the two PWM
outputs.

**The display** has, from the top:

- the overview strip: the whole capture, with a frame around the part in
  view;
- the time ruler: time 0 is the trigger, or the first sample of a capture
  without one;
- a row for each channel: its colour, its name, its decoder (`UART`,
  `I2C`, `SPI MOSI` ...) and its trigger condition as a small red symbol.
  The red dashed line marked **T** is the trigger;
- a line of readouts: the cursors, the pulse under the pointer, and a
  measurement of the channel under the pointer across the view.

**The table** below the display lists what the decoders found, and at the
very bottom the **status line** says what happened last: connected,
capturing, captured, decoded, saved, or what went wrong.

Every control has a tooltip.

## 4. Capturing

Choose a rate and a number of samples, and press **Run** (or Space, with
the pointer in the display). The status line reports "Captured 1000000
samples at 10.0 MHz, triggered".

**Rate.** 1 kHz to 200 MHz. Sample at least four times faster than the
fastest signal, better ten times: a 115200 baud UART is comfortable at
1 MHz, a 1 MHz SPI clock at 10 MHz. Too slow a rate does not show as
an error; it shows as pulses that are uneven or missing, and as decoded
bytes that are wrong. The time readouts are no finer than one sample:
5 ns at 200 MHz, 100 ns at 10 MHz.

**Samples.** 10 k to 200 M. Rate and samples together give the time
captured:

| Samples | at 1 MHz | at 10 MHz | at 100 MHz | at 200 MHz |
|---------|----------|-----------|------------|------------|
| 1 M     | 1 s      | 100 ms    | 10 ms      | 5 ms       |
| 10 M    | 10 s     | 1 s       | 100 ms     | 50 ms      |
| 200 M   | 200 s    | 20 s      | 2 s        | 1 s        |

The analyzer keeps a capture in its own memory and the PC reads it
afterwards, so the PC's speed does not matter while capturing. The
memory stores changes, not samples: a long capture of a quiet signal
costs almost nothing (200 million samples with two pulses in them come
back in three seconds), while a signal that changes all the time fills
the memory sooner, and the capture may then hold fewer samples than
asked for. The status line says how many there are. The server keeps the
capture in the PC's memory, two bytes a sample: 400 MB for 200 M.

**Only the channels that are on are captured** (section 5). Turn off
what you do not need.

**Stop** ends a capture that is waiting for its trigger or still
running; what was captured so far is shown.

**Repeat** captures again and again until Stop, like a scope's Run. Each
new capture keeps the zoom and position of the view, and all decoders run
again, so you can watch one part of the traffic while changing the
circuit.

**Stream** sends the samples to the PC over USB while they are taken,
instead of into the analyzer's memory. It has no trigger, works up to
100 MHz, and is limited by USB to about 40 MB/s: all 16 channels at
20 MHz, 4 at 50 MHz, 2 at 100 MHz. Captures into the memory are faster,
have a trigger and are the default; leave Stream off unless you have a
reason.

### Into the memory, or streamed

The two differ in where the samples go while they are taken.

- **Into the memory** (the default): the analyzer's FPGA writes them to
  its own RAM, 1 Gbit, at the full 200 MHz, and the PC reads them
  afterwards at whatever speed USB manages; USB never limits the rate.
  The FPGA stores changes, not samples, so a quiet signal costs almost
  nothing. The hardware trigger works on this path. The limit is the
  memory: one capture, and then it is over.
- **Streamed**: the samples go out over USB 2.0 as they are taken,
  uncompressed (each channel costs one bit a sample, whatever the signal
  does), and USB carries about 40 MB/s: rate x channels / 8 must fit.
  There is no hardware trigger, so start and stop conditions are tested
  by the server on every sample. The analyzer's own buffer is small: the
  PC reads without pause. In return a stream never has to end, and the
  PC sees everything, which is what Segments (section 6) need.

## 5. Channels and names

A row is shown for each channel that is on, captured or decoded. **All
channels** shows all 16.

- **Click a label** to turn its channel on or off. A channel that is off
  is dimmed, and not part of the next capture.
- **Right-click a label** for the channel's menu: its trigger, its name
  and its decoder.

<img src="images/manual-channel-menu.png" alt="A channel's menu" width="400">

**Name ...** gives the channel a name, such as `TX` or `SDA`, shown in
place of D0 .. D15 in the display, in the table, and in the VCD and CSV
files. An empty name gives the channel its number back.

## 6. Triggers, and stopping

Without a trigger a capture starts the moment you press Run. With one,
the analyzer waits for a condition and captures around it, so that every
capture shows the same event in the same place.

Set the condition in the channels' menus:

| | |
|---|---|
| Trigger on rising edge | the channel goes from low to high |
| Trigger on falling edge | the channel goes from high to low |
| Trigger while high / low | the channel has that level |
| No trigger | the channel does not matter |

Several channels may have a condition; **all must hold at once**, and at
most one of them may be an edge. "D7 falling" triggers on an SPI chip
select; "D0 rising while D3 is high and D4 is low" is one edge and two
levels. Levels alone trigger as soon as they all hold. A small red symbol
at the right of a label shows its condition.

**Pre-trigger %** is how much of the capture lies before the trigger: 10
shows a little of what led up to it and mostly what followed; 90 mostly
what led up to it.

The status line shows "waiting for trigger ..." until the condition is
met. If it never is, press **Stop**: you get what the analyzer saw so
far, without a trigger mark, which usually shows why (the wrong channel,
the wrong edge, or the threshold). The trigger is in the analyzer's
hardware and sees every sample: in the tests a single 62 ns pulse, once
a second, triggers every time.

The trigger is a condition on levels and edges. Triggering on a decoded
value ("the byte 9F") is not possible; capture more, and use Find in the
table (section 9).

### Stopping on a condition

A trigger starts a capture; a **stop condition** ends it. Together they
capture exactly the stretch between two events: one SPI transfer (start
where chip select falls, stop where it rises), the time a pin is high,
or the gap between two bursts.

<img src="images/manual-stop-menu.png" alt="The stop condition, in a channel's menu" width="486">

Set it in a channel's menu, under **Stop the capture**: on a rising or
falling edge, or when high or low. As with the trigger, several channels
may have a condition, all must hold at once, and at most one may be an
edge; an orange symbol left of the trigger's shows it on the label. The
same channel may have both: trigger on D7 falling, stop on D7 rising.

The capture then ends where the stop condition is first met after the
trigger (or after the start, without a trigger), and a tenth as much
again is kept after it, so that you see the stop. An orange dashed line
marked **Stop** shows where; the display opens on the stretch from the
trigger to the stop; and the status line says how long it took:
"stopped 127.9 µs after the trigger". If the condition never comes, the
whole capture is kept, and the status line says so.

![From chip select falling (T) to rising (Stop): one SPI transfer](images/arduino-stop.png)

How it works matters for choosing the settings. The analyzer's hardware
can only start on a condition; the stop is found by the server in the
samples afterwards. So:

- **Samples** must be enough for the longest the stretch may take. Into
  the analyzer's memory, the capture still runs its full length before
  it is cut; a quiet signal costs little memory, but the time is the
  time: 10 M samples at 1 MHz take 10 s.
- **Streaming** ends early instead: the server watches the samples as
  they arrive, and halts the analyzer the moment the stop condition
  comes. A stream of 10 s at 10 MHz told to stop where chip select falls
  ends after a fraction of a second.
- **Pre-trigger %**: with a stop condition, a small share, 1 %, keeps the
  capture to what matters.
- The stop condition's channels are always captured, even if they are
  turned off.

### Segments: every stretch, over a long time

**Segments** (in the first row, next to Stream) repeats the start and
stop again and again: the analyzer streams, the server watches every
sample, and keeps only the stretches from the trigger to the stop
condition, one after the other, with a margin of 100 µs before and
after each, and throws the rest away. This is how you catch the rare
event over a minute or an hour: firmware that raises a spare pin around
what you want to see (an interrupt handler, a transfer, an error path),
a chip select, or a "busy" line.

Set the trigger (where each segment starts) and the stop condition
(where it ends) in the channels' menus, tick Segments, and choose under
**Samples** how much to keep in all. Press Run. The capture runs until
Samples are full or you press **Stop**, and the display says how far it
is: "443 segments in 3.00 s ...".

![Segments: each burst from D4 rising to falling, with the time between them](images/arduino-segments.png)

The segments are shown side by side, each joined to the next by a double
line marked with the time that was left out (**+8.84 ms**). The ruler,
the cursors, the readouts and the table give the real times, from the
first start: B-A across a join is the real time between the two points.
**PageDown** and **PageUp** show the next and the previous segment, the
whole of it. Decoders, measurements and the pulse under the pointer keep
to the segments: nothing is decoded across a join, and a join is not an
edge. Saved as VCD, a gated capture keeps its real times.

What it costs: streaming's limits (100 MHz at most, and fewer channels
the faster: 2 at 100 MHz, 16 at 20 MHz), and only what is kept takes
memory. A minute of a 2 MHz stream, 120 million samples, with a burst
every 7 ms kept 8870 segments in 8 million samples.

**The table of segments** appears beside the decoded data: each
segment's number, the time of its start, its length from start to stop,
and the gap since the one before ended. Choose a row to see that
segment. *Save segments as CSV* in the File menu writes all of it, with
the samples, for a spreadsheet: how long each transfer took, how the
gaps vary, which one was the odd one out.

![The table of segments beside the decoded data: the Uno's bursts, each 257 µs, with the irregular gaps between them; row 6 chosen](images/manual-segments.png)

The CSV file has a line for each segment; the times in seconds:

```
segment,first_sample,last_sample,start_sample,stop_sample,start_s,length_s,gap_s
1,0,913,200,713,0.000000000,0.000256500,
2,914,1829,1114,1629,0.001786000,0.000257500,0.001529500
3,1830,2744,2030,2544,0.010585000,0.000257000,0.008541500
4,2745,3660,2945,3460,0.014875500,0.000257500,0.004033500
5,3661,4577,3861,4377,0.026178500,0.000258000,0.011045500
```

### Triggering on decoded data

The analyzer triggers on levels and edges. To start where a decoder
finds something, the word "ERROR" on a UART, an SPI command, an I2C
address, a CAN identifier, right-click the channel that has the decoder
and choose **Trigger on decoded data ...**. Type what to find, as
**text** (`Arduino`) or as **hex values** (`EF 40`, `0x123`), one after
the other. The label shows it in red: `=Arduino`.

<img src="images/manual-match-menu.png" alt="Trigger on decoded data, in a decoded channel's menu" width="252"> <img src="images/manual-match-dialog.png" alt="What to find: text or hex values" width="266">

Press Run: the analyzer streams, the server decodes as the samples come
("looking for the decoded data, 3.2 s ..."), and the capture is the
stretch around the place where the values are first found, with the
trigger, **T**, at the very first sample of the first of them, and
Pre-trigger % before it.

![Triggered where the UART says "Arduino": T at its first bit](images/arduino-match.png)

The values are compared with what the decoder finds, in order: data
bytes, and also I2C addresses (`48 12` is a read from 48h of 12), CAN
identifiers and WS2812 colours. The channels' triggers are not used then,
a stop condition is. As it streams: 100 MHz at most, and the decoding has
to keep up, so the lower the rate the better (a UART at 2 MHz, SPI at 20).
Press Stop to give up; you get the newest samples without a trigger.
*No trigger on decoded data* in the same menu removes it.

## 7. Looking around

| | |
|---|---|
| wheel, `+` `-`, Up Down | zoom around the pointer |
| drag, Left Right | pan |
| right drag | zoom to the range dragged over |
| right click, `F` | show the whole capture |
| PageDown, PageUp | the next, the previous segment (section 6) |
| `T` | to the trigger |
| Home, End | to the start, the end |
| the overview strip | click or drag in it to move the view |
| Space | capture (Run) |
| Ctrl+Q | close the window |

The keys work with the pointer in the display. Any part of any capture
draws at once, however large the capture: the server keeps summaries of
it, and sends only what the display's width can show. Zoomed far out, a
busy stretch of a signal is drawn as a solid block; zoom in to see its
edges. Zoomed far in, every sample is a step.

## 8. Measuring: cursors and pulses

![Cursors A and B, the pulse under the pointer, and the channel measured across the view](images/manual-cursors.png)

**The pulse under the pointer.** Point at a signal: a bracket marks the
pulse there, and the readout line gives its width, the period with its
neighbour, the frequency and the share that is high: `D0 high 500 µs,
period 1.00 ms (1.00 kHz), high 50 %`. No clicking is needed; this is the
quickest way to read a baud rate (the narrowest pulse is one bit) or a
clock.

**In view.** At the right of the same line: the channel under the
pointer measured across the part in view: its average frequency, the
number of rising edges, and the share that is high. Zoom to a burst to
count its clock pulses.

**Cursors.** Click sets cursor **A**, shift-click cursor **B**. With an
edge near the pointer, the cursor goes exactly onto the edge; otherwise
where you clicked. The readout shows both times and the difference, with
its frequency: `A 20.0000 ms  B 20.7748 ms  B-A 774.8 µs (1.29 kHz)`.

| | |
|---|---|
| click, shift-click | cursor A, B |
| drag a cursor | move it |
| `N`, `P` | cursor A to the next, previous edge of the channel under the pointer |
| Escape | remove the cursors |

`N` walks a signal edge by edge, however far apart the edges are: point
at a channel, press `T` for the trigger and `N` repeatedly.

## 9. Decoding: UART, I2C, SPI, I2S, 1-Wire, CAN, WS2812

A decoder belongs to the channel that carries the data. Right-click that
channel's label, choose **Decode as ...**, and fill in the protocol's
settings and the other channels it needs. The label then shows the
protocol; the decoded values are drawn over the channel, each in a box
from its first bit to its last; and the table lists them. Every decoder
runs again on each new capture, over the whole capture and not just the
view.

Any number of channels can have decoders at once, of the same or
different protocols. To change one, choose **Decode as** again (the
dialog opens with its settings); to remove one, **Remove the ... decoder**
in the menu; **Remove decoders** in the toolbar removes all.

**Decoded values** chooses how values are shown: hex, ascii (text; bytes
that are not printable stay hex) or dec.

### UART

<img src="images/manual-uart-dialog.png" alt="The UART dialog" width="272" align="right">

On the channel with the serial line: TX or RX, each its own decoder.

- **Baud rate**: any whole number. If you do not know it, point at the
  narrowest pulse of the signal: its width is one bit, and the baud rate
  is 1 / width (8.68 µs is 115200).
- **Data bits**, **Parity** (none, even, odd), **Stop bits** (1, 1.5, 2).
- **Inverted (idle low)**: for lines that rest low.

A byte with a wrong parity bit or a missing stop bit is listed with
"parity error" or "framing error". Many framing errors mean a wrong baud
rate or too low a sample rate.

<br clear="right">

### I2C

On the channel with **SDA**; the dialog asks for **SCL**. The display
shows a dot for each start (S) and stop (P), addresses as `W 3C` or
`R 48` (7 bits, with the direction), and the data bytes. A byte nobody
acknowledged is marked `NAK`; the last byte of a read always is, since
that is how the master ends it.

### SPI

<img src="images/manual-spi-dialog.png" alt="The SPI dialog" width="274" align="right">

On a data channel. MOSI and MISO are two decoders, one on each channel,
with the same clock and chip select.

- **Data line**: MOSI or MISO. It only labels the channel.
- **Clock**, and **Chip select** with its active level (low, nearly
  always). With a chip select, a word starts when it becomes active, and
  the clock is ignored while it is not. Without one (*none*), words are
  found from the pauses in the clock: a pause longer than one and a half
  clock periods starts a new word.
- **Data read on** the clock's rising or falling edge. SPI modes 0 and 3
  read on the rising edge, modes 1 and 2 on the falling one.
- **Bits per word** (8, or 16 and others), **MSB first**.

If the bytes look shifted by a bit, the edge is wrong; if they look
mirrored (`9F` as `F9`), it is the bit order.

<br clear="right">

### I2S

On the data channel; the dialog asks for the **Bit clock**, the **Word
select** channel, the **Bits per sample** (16, up to 32) and the
**Format**: *i2s* (Philips: the data a bit after the word select changes)
or *left* (left-justified: at the change). Samples are listed as left and
right, and drawn as `L 1000`, `R 8000`.

### 1-Wire

On the data line; no settings. Standard speed, read by the width of each
low pulse: a reset (over 380 µs) and the device's answer, *presence*,
after it (`RESET`, or `RESET, no device`), then bytes, lowest bit first.
Reads and writes look the same on the wire, so both are listed as data.
A sample rate of 500 kHz or more; decoding starts at the first reset.

![1-Wire: a DS18B20 read, reset with presence, Skip ROM (CC), Read Scratchpad (BE), the scratchpad](images/arduino-onewire.png)

### CAN

On the CAN controller's RX or TX pin (a logic level, high recessive), not
on the bus wires themselves; the dialog asks for the **Bit rate**. Each
frame is shown as its start, `ID 123` (eight digits for a 29-bit
identifier, `RTR` for a remote frame), `DLC 2`, the data, `CRC 365A`,
`ACK` and its end. Stuff bits are taken out. A CRC that does not check,
a missing acknowledge or a stuff error shows red. Decoding starts after
11 recessive bits.

![CAN: identifier 0C1h, four bytes, the CRC and the acknowledge](images/arduino-can.png)

### WS2812

On the data line of "NeoPixel" LEDs; the dialog asks for the **Colour
order** on the wire (GRB for most). Each LED is drawn in its own colour
with its value, `#FF8000`, and listed as `led 0`, `led 1` ...: its place
in the chain. A low of 50 µs or more latches the colours and starts the
chain again (`RESET`). A sample rate of 4 MHz or more, better 10.

![WS2812: eight LEDs, each drawn in its colour](images/arduino-ws2812.png)

### The table

![Find "Logic" in the UART data](images/manual-find.png)

The table lists every decoded item in order of time: when, on which
channel, what (data, address read or write, start, stop; left and right
for I2S), its value, and as text where it is a character. **Choose a
row** and the display zooms to that item, with cursor A on its start.

**Find** narrows the table as you type, to

- a text in a type or value: `address`, `stop`, `3C`;
- a text the data spells: `Hello` finds the five bytes in a row;
- bytes in a row, in hex: `48 65 6C`, or `9F 00` for the start of every
  SPI transfer.

This is how you find one event in a long capture: capture plenty, find
the bytes, choose the row.

## 10. The PWM outputs

The analyzer has two outputs, PWM1 and PWM2, that make square waves: a
simple signal generator. Tick **PWM1** or **PWM2**, type a frequency in
Hz (1 to 20 000 000; Enter applies it) and set the share that is high in
percent. The outputs keep running when the programs end, until they are
turned off or the analyzer is unplugged.

Wire PWM1 to CH0 for a first test of the analyzer on its own: tick PWM1,
press Run, point at the signal and read its frequency. `make check-hw`
does the same as an automatic self-test.

## 11. Files, setups and the session

<img src="images/manual-file-menu.png" alt="The File menu" width="336">

- **Save the capture as VCD**: all samples of the channels captured,
  with their names, for GTKWave, PulseView and other programs. The
  server writes the file, so on the server's computer.
- **Save the display as PNG**: a picture of the display as it is, with
  cursors and decoded values.
- **Save decoded data as CSV**: what the table shows (so after Find, only
  what was found): time, first and last sample, channel, type, value in
  hex and decimal, and text.
- **Save segments as CSV**: a gated capture's segments (section 6).
- **Save setup**, **Load setup**: a setup is everything you set: rate,
  samples, threshold, pre-trigger, Stream and Segments, the channels that
  are on, names, triggers and stop conditions, decoders with their
  settings and a trigger on decoded data, the format, and the part of the
  capture in view. Its view is kept relative to the trigger, so after
  loading a setup and pressing Run you see the same part of the traffic
  as when you saved it. Setups are small JSON files, easy to read and
  edit; `examples/arduino/setups` has some.
- **About LogicBridge**: the version, and a small analyzer decoding its
  own name.

`logicbridge-gui --setup FILE` (or `./logicbridge.sh --setup FILE`)
starts with a setup.

**The session.** What you set is also kept from one run of the GUI to the
next, in `~/.config/logicbridge/session.json`: close the window, start
again, and everything is as you left it. Delete that file to start from
the defaults.

## 12. The web interface

```
bin/logicbridge-server --web 8080
```

serves the same interface to browsers at `http://localhost:8080/`: the
same display, mouse and keys, channel menus, decoders, table and PWM
outputs, and the same About box.

![The browser client](images/web-decoded.png)

The new decoders and triggers work there the same way:

![In a browser: 1-Wire, CAN and WS2812 on the simulator, triggered where the CAN data is CA FE (=CA FE on its label)](images/web-new-decoders.png)

The differences:

- Files are downloads: PNG, CSV and setups (the same setup files as the
  GTK GUI's), not VCD.
- The session is kept in the browser, for each browser by itself.
- A setup file put in the server's `web/` directory opens with the page:
  `http://localhost:8080/?setup=NAME`.

The GTK GUI, browsers and scripts can be connected at the same time
(section 15). To reach the page from another computer, a tablet or a
phone, add `--listen 0.0.0.0`. There is no password: do that only on a
network you trust.

## 13. The command line: la-cli

`la-cli` talks to the analyzer directly, without the server (and not
while the server has it).

```
bin/la-cli info                            # the model and its state
bin/la-cli pins 5                          # the inputs' levels now, 5 times
bin/la-cli pwm 1 1M 25                     # PWM1: 1 MHz, 25 % high
bin/la-cli pwm 1 off
bin/la-cli capture -r 10M -n 1M -c 0-8 --trigger 7f --pre 30 -o uno.vcd
```

`capture` takes the rate (`-r`, with k and M), the samples (`-n`), the
channels (`-c 0-3,8`), the threshold in volts (`-t`), a trigger and
`--pre` percent before it, `--stream`, and a VCD file to write (`-o`).
A trigger is written as channel numbers with a letter each: `r` rising,
`f` falling, `h` high, `l` low; `0r,3h` is D0 rising while D3 is high.
It prints a summary of every channel:

```
Capturing 1000000 samples of 9 channels at 10.000 MHz, threshold 1.60 V
Got 1000000 samples in 0.12 s, trigger at sample 304936
Ch  high%   rising   freq           period min .. max
D0  50.0    100      999.048 Hz     1.001 ms .. 1.001 ms
D1  72.3    1886     19.108 kHz     17.000 us .. 1.658 ms
...
Wrote uno.vcd
```

`-f DIR` says where the firmware is, `-v` tells more about what happens
on USB.

## 14. Scripting in Python

The server's protocol is lines of JSON over TCP (port 5027), simple
enough to use without a library. [PROTOCOL.md](PROTOCOL.md) describes
every request; this is a complete client:

```python
import json, socket

class LogicBridge:
    def __init__(self, host="127.0.0.1", port=5027):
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
            message, payload = self.receive()
            if "event" in message:
                continue                      # capturing, capture, ...
            if not message["ok"]:
                raise RuntimeError("%s: %s" % (cmd, message["error"]))
            return message, payload
```

and this uses it:

```python
la = LogicBridge()
print("Analyzer:", la.hello["model"]["name"])

# 100 ms of D0 .. D7 at 10 MHz, triggered where D7 falls
reply, _ = la.request("capture", rate=10e6, samples=1_000_000, channels=0x00FF,
                      trigger="7f", pre=10, timeout=5)
print("Captured", reply["capture"]["samples"], "samples, trigger at",
      reply["capture"]["trigger_sample"])

m, _ = la.request("measure", ch=0)
print("D0: %.1f Hz, %.0f %% high" % (m["freq"], m["duty"]))

d, _ = la.request("decode", protocol="uart", ch=1, baud=115200)
print("UART:", "".join(chr(i["v"]) for i in d["items"] if i["k"] == "data"))

# The samples themselves: 16 bits each, bit N is channel DN
_, payload = la.request("samples", first=0, last=8)
print([int.from_bytes(payload[i:i + 2], "little") for i in range(0, 16, 2)])
```

On the simulated analyzer it prints

```
Analyzer: LA2016
Captured 1000000 samples, trigger at 100000
D0: 1000.0 Hz, 50 % high
UART: Hello from LogicBridge! ...
[77, 77, 109, 109, 109, 109, 109, 109]
```

With this an analyzer becomes a test instrument: a script can capture,
decode and check what a circuit sends, again and again. The scripts in
`examples/arduino` (`check.py`, `check_gray.py`, `check_pulse.py`,
`bench.py`) do that for the Arduino programs, and are examples to start
from. A capture a script makes appears in every GUI that is connected.

Start and stop conditions are `trigger` and `stop_on` in the `capture`
request, and `gate: true` makes it a capture of segments. The segments
come as a binary list, 24 bytes each:

```python
import struct

reply, _ = la.request("capture", rate=2e6, samples=10_000_000, channels=0x12,
                      trigger="4r", stop_on="4f", gate=True, duration=10)
_, payload = la.request("segments")
for first, last, start, stop, at in struct.iter_unpack("<IIIiq", payload):
    print("a segment of %d samples, %.6f s after the first" % (last - first, at / 2e6))
```

`examples/arduino/check_stop.py` and `check_segments.py` use both.

## 15. Several clients, and other computers

The server keeps one capture, the most recent, and serves any number of
clients at once. Start a capture from a script and the GUI shows it;
look at the same capture in the GTK GUI and in a browser, each with its
own view, cursors and decoders. Only one capture runs at a time: a second
Run while one is running gets "busy".

The server can run on the computer the analyzer hangs off, with the GUI
elsewhere on the network:

```
bin/logicbridge-server --listen 0.0.0.0 --web 8080      # there
bin/logicbridge-gui --host THAT-COMPUTER                # here
```

`make install` also installs a systemd user unit that starts the server
at login; the README's *On another computer* shows how. Again: no
password, so only on a network you trust.

## 16. Trying it without a circuit

**The simulated analyzer.** `./logicbridge.sh --sim` needs no hardware,
and its signals are always the same:

| Channel | Signal |
|---------|--------|
| D0 | 1 kHz square wave |
| D1 | UART 115200 8N1: "Hello from LogicBridge!" |
| D2, D3 | I2C SCL, SDA: write 00 AF to 3Ch, read 12 34 from 48h |
| D4 .. D7 | SPI clock, MOSI, MISO, chip select: 9F 00 00 00 out, FF EF 40 18 back |
| D8 | 10 kHz, 25 % high |
| D9 .. D11 | I2S bit clock, word select, data: 48 kHz, 16 bits |
| D12 | 1-Wire: reset, presence, Read ROM (33) and a ROM code |
| D13 | CAN at 250 kbit/s: a standard and an extended frame |
| D14 | WS2812: four LEDs, red, green, blue and 123456 |

A first tour: Run; right-click D1, *Decode as UART*, Decode; set
*Decoded values* to ascii; type `Logic` in Find and choose a row.

**An Arduino Uno.** `examples/arduino` has a program that makes the same
signals on real pins, the wiring, ready setups for each bus and scripts
that check every byte; its [README](../examples/arduino/README.md) walks
through it with screenshots.

![The Uno's pins wired to the analyzer's channels](images/arduino-wiring.svg)

**The analyzer alone.** Wire PWM1 to CH0 (section 10).

## 17. Troubleshooting

**"cannot connect to logicbridge-server".** The server is not running:
`./logicbridge.sh` starts both. Or it listens on another port: give the
GUI the same `--port`.

**"no Kingst analyzer found on USB".** Not plugged in, or not allowed:
`lsusb` should list a device with ID `77a1:01a2`. If it does, the udev
rule is missing: `sudo make install-udev`, then plug the analyzer in
again. Another program may also have it: close KingstVIS, PulseView, or
a second `logicbridge-server`; `la-cli` cannot use the analyzer while the
server has it.

**"cannot find ..." a firmware file.** Run `make firmware
KINGSTVIS=path/to/KingstVIS`, or point to the files with `-f DIR` or
`$KINGST_FIRMWARE_DIR`. The README's *The firmware* lists where they are
looked for.

**The analyzer was unplugged while the server ran.** Plug it in again;
the server is written to open it anew, loading the firmware, when it is
next used. If it does not, start the server again.

**All lines are flat.** Check the ground wire first, then the threshold
(a 1.8 V signal never crosses 1.6 V reliably: choose 1.8 V CMOS), then
whether the channels are on and wired where you think: `bin/la-cli pins`
(without the server running) shows the inputs' levels as they are now.

**An unconnected channel shows noise or copies its neighbour.** Open
inputs float. Turn the channel off, or ignore it.

**"waiting for trigger ..." and nothing happens.** The condition is never
met. Press Stop and look at what was captured: the channel may idle at
the other level, or the edge may be the other one. Remember that all
conditions must hold at the same time.

**Pulses look uneven, or decoded bytes are wrong here and there.** The
sample rate is too low for the signal: use at least four samples a bit,
better ten. Point at the narrowest pulse to see how many samples it has.

**UART shows framing errors or nonsense.** Wrong baud rate (measure the
narrowest pulse), the line is inverted, or the wrong number of data
bits. Boards with a resonator or an awkward clock can be a few percent
off: an Arduino Uno's "115200" is really 117647, which still decodes.

**SPI bytes are shifted or mirrored.** Shifted by a bit: the other clock
edge. Mirrored: the bit order. Words that start in the middle: give the
decoder the chip select channel.

**I2C shows nothing.** SDA and SCL swapped (the decoder is set on SDA),
or the capture has no start condition in it: capture longer, or trigger
on SDA falling.

**The capture has fewer samples than asked for.** Stop was pressed, or a
signal that changes constantly filled the analyzer's memory. Turn off
busy channels you do not need, or lower the rate.

**"the stop condition was not met".** The capture ran its full length
without the condition coming after the trigger: the whole capture is
kept. Check the channel and the edge as for a trigger; the stop is looked
for after the trigger only.

**"Segments need a trigger ... and a stop condition".** Segments repeat
start and stop: set both in the channels' menus.

**"no segment: the start condition never came".** Within the time it
ran (until Stop, or until `duration`), the trigger condition never held.
Remember that in a stream the server tests it, on the channels streamed.

**"looking for the decoded data ..." and nothing comes.** First decode
an ordinary capture with the same decoder and check that the values are
there, spelled the same way: text is matched exactly, upper and lower
case; hex values must be the values the table shows (an I2C address is 7
bits, 48 not 90). At high rates the decoding may not keep up: lower the
rate.

**A UART is not decoded at the start of each segment.** The decoder
waits for the line to be idle for a whole frame before it trusts a start
bit. The margin before each segment is 100 µs, enough for 115200 baud;
for slower lines ask the server for a larger `margin` (from a script, in
samples).

**Stream says it works up to 100 MHz.** It does; capture into the
analyzer's memory (Stream off) for 200 MHz.

**The window shows yesterday's settings.** That is the session (section
11); delete `~/.config/logicbridge/session.json` for the defaults.
