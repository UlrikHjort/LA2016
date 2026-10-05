# LogicBridge

Software for Kingst logic analyzers, in Ada, instead of the vendor's
KingstVIS. **Developed and tested on a Kingst LA2016** (hardware revision
a2, sold as an InnoMaker "LA1010"; 16 channels, 200 MHz, 1 Gbit memory).
The protocol is shared by the Kingst LA2016, LA1016 and LA1010 families.

- **An Ada library** (`src/`, packages `Kingst.*`): a libusb binding,
  loading the analyzer's firmware, identifying the model, captures into
  the analyzer's memory with hardware triggers, streaming, the input
  threshold and the two PWM outputs, sample decoding, VCD files, and a
  simulated analyzer.
- **`la-cli`**, a command line tool: information, captures with a
  summary of every channel, VCD files, PWM.
- **`logicbridge-server`**, which owns the analyzer and serves it over a
  documented protocol ([docs/PROTOCOL.md](docs/PROTOCOL.md)): JSON lines
  over TCP, with binary payloads. It keeps the capture and does the work
  on it: views for drawing any capture quickly, measurements, and UART,
  I2C, SPI, I2S, 1-Wire, CAN and WS2812 decoding; it can also trigger on
  what a decoder finds.
- **`logicbridge-gui`**, a GtkAda front end: a row for each channel in
  use, zoom and pan by mouse and keys, an overview of the whole capture,
  triggers, stop conditions and segments (with a table of them), triggers
  on decoded data, names and decoders set on each channel, cursors that
  snap to edges, the pulse under the pointer measured, decoded bytes drawn over
  their channels and listed in a table to search, repeated captures, the
  PWM outputs, and files: VCD, PNG, CSV and setups.
- **A web interface**: `logicbridge-server --web 8080` serves the same
  interface to any browser.
- **Test signals on an Arduino Uno** (`examples/arduino/`): UART, I2C,
  SPI and two square waves at once, the same as the simulator makes,
  with scripts that check every decoded byte, every sample of a capture
  (a Gray-code counter), the trigger and the decoders' settings, and GUI
  setups (screenshots in its README).

```
 logicbridge-gui --+                                        
 scripts   --------+-- TCP 127.0.0.1:5027 -- logicbridge-server -- USB -- LA2016
 browsers  --------+-- HTTP + WebSocket (--web PORT)
```

## Requirements

- GNAT (tested with GNAT 10) and gprbuild
- libusb-1.0 (the library itself; the `-dev` package is not needed)
- GNATCOLL, for the server: `libgnatcoll19-dev` on Ubuntu 22.04
- GtkAda, for the GUI: `sudo apt install libgtkada20-dev`
- Python 3, for the protocol tests
- For the Arduino examples: `apt install gcc-avr avr-libc avrdude`

`make deps-check` tells which of these are missing, and on Debian and
Ubuntu the exact `apt install` command for them; `make deps` runs that
command, after asking. It also lists what the tests and the Arduino
examples use (Firefox, Xvfb and xdotool, numpy, the AVR tools). `make`
builds what can be built and says what it left out, and why.

## The firmware

The analyzer keeps no program of its own: on every power-up the host
loads the firmware of its USB controller and the bitstream of its FPGA.
Both belong to Kingst and are not distributed here (nor may they be: see
*Licence*). You take them from your own copy of Kingst's software,
KingstVIS, which is free to download:

1. **Download the Linux version of KingstVIS** from Kingst's website
   (www.qdkingst.com, under Download), also if you use Windows: the
   extraction reads the Linux program. Tested with KingstVIS 3.6.5.
2. **Unpack it** anywhere, for example in `~/prg`:

   ```
   tar -xzf KingstVIS_*_linux.tar.gz -C ~/prg
   ```

   It unpacks to a folder `KingstVIS` with a program, also called
   `KingstVIS`, inside. Nothing needs to be installed or run.
3. **Extract the files**, here in this folder:

   ```
   make firmware KINGSTVIS=~/prg/KingstVIS/KingstVIS
   ```

   This fetches the sigrok project's extraction script
   (`sigrok-fwextract-kingst-la2016`, GPL; kept in `obj/`, not in this
   project) and runs it on the program; it needs git, Python 3 and the
   internet. The files land in `firmware/`: the USB controller's
   `kingst-la-01a*.fw` and the FPGA bitstreams `kingst-*-fpga.bitstream`
   for every model Kingst's software knows. An LA2016 like ours uses
   `kingst-la-01a2.fw` and `kingst-la2016a2-fpga.bitstream`.
4. **Check** with the analyzer plugged in:

   ```
   bin/la-cli -v info
   ```

   prints `Uploading MCU firmware firmware/kingst-la-01a2.fw`, `Uploading
   FPGA bitstream ...` and the model. Once loaded they stay until the
   analyzer is unplugged; until then it says `FPGA bitstream already
   loaded`. If a file is missing it says `cannot find` and its name.

The files are looked up in the directory given with `-f`, in
`$KINGST_FIRMWARE_DIR`, in `firmware/` (here, and next to the programs'
`bin/`), in `~/.local/share/logicbridge/firmware`, in
`share/logicbridge/firmware` where the programs are installed (`sudo
make install-firmware` copies them there), and where sigrok keeps them
(`~/.local/share/sigrok-firmware`, `/usr/share/sigrok-firmware`): if you
use sigrok or PulseView with the analyzer already, their files work
here too, and there is nothing to do.

Without the files, everything else still works on the simulated
analyzer (`--sim`), including all of `make check`, `check-web` and
`check-gui`.

The analyzer needs a udev rule for use without root: `sudo make
install-udev` (members of the `plugdev` group, and whoever is logged in).
KingstVIS installs one too (`/etc/udev/rules.d/99-Kingst.rules`), which
opens the analyzer to everyone.

## Building

```
make                  # la-cli, logicbridge-server, logicbridge-gui into bin/
make check            # decoder tests, and the server on its simulated analyzer
make check-web        # the browser client, in headless Firefox
make check-gui        # the GtkAda GUI, on an invisible display (tests/gui_driver.py)
make check-hw         # a loopback test on the analyzer: wire PWM1 to CH0
```

### Installing

```
make                              # as yourself
sudo make install                 # into /usr/local; or PREFIX=...
sudo make install-udev            # the analyzer on USB without root
sudo make install-firmware        # firmware/ to /usr/local/share/logicbridge
```

The programs also run from `bin/` without installing. `make package`
packs what is built as a tarball with an `install.sh`, for another
computer of the same kind; the firmware is never in it.

### On another computer

The server can run on the computer the analyzer hangs off, with the GUI,
scripts and browsers elsewhere on the network. There, as yourself:

```
mkdir -p ~/.config/logicbridge
echo 'LOGICBRIDGE_SERVER_ARGS=--listen 0.0.0.0 --web 8080' > ~/.config/logicbridge/server.conf
systemctl --user enable --now logicbridge-server
```

and from anywhere: `bin/logicbridge-gui --host THAT-COMPUTER`, or a
browser at `http://THAT-COMPUTER:8080/`. The server opens the analyzer
again by itself after it was unplugged, loading its firmware anew. A
capture is kept in the server's memory, two bytes a sample: the largest,
200 million samples, needs 400 MB. The protocol has no password: only on
a network you trust.

## Using it

**[The user manual](docs/MANUAL.md)** has all of it, step by step, with
pictures: connecting, capturing, triggers, measuring, the decoders,
files, the browser, the command line, scripting and troubleshooting.
What follows is the short version.

```
./logicbridge.sh                  # the server and the GUI; --sim without an analyzer
```

or the two by themselves, `bin/logicbridge-server &` and
`bin/logicbridge-gui`. Installed, the launcher is `logicbridge`.

![The Uno's I2C traffic, decoded](docs/images/arduino-i2c.png)

**Capturing.** Choose a rate, a number of samples and the logic's level
(the input threshold), and press Run, or Space with the pointer in the
display. Repeat captures again and again until Stop. A new capture as
long and as fast as the one before keeps what was in view.

**Channels.** A row for each channel that is on, captured or decoded;
"All channels" shows all 16. Click a label to turn its channel on or off.
Right-click it for the channel's menu:

- its trigger: rising or falling edge, high or low; all conditions must
  hold at once, and one channel may have an edge;
- **Stop the capture** on a condition, set the same way: the capture ends
  where it is met after the trigger, such as chip select rising after it
  fell; and with **Segments**, every such stretch is kept from a stream
  that runs as long as you like, the rest thrown away (the manual's
  section 6);
- its name, shown in place of D0 .. D15, and used in the files saved;
- **Decode as** UART, I2C, SPI, I2S, 1-Wire, CAN or WS2812, which asks
  for the protocol's settings and the other channels it needs. A decoder
  belongs to the channel carrying the data; the label shows the protocol,
  and all decoders run again on every new capture;
- on a decoded channel, **Trigger on decoded data**: the capture starts
  where the decoder finds given text or bytes, `Arduino` or `EF 40`.

**Looking.**

| | |
|---|---|
| wheel, `+` `-` | zoom around the pointer |
| drag, Left Right | pan |
| right drag | zoom to the range dragged over |
| right click, `F` | show everything |
| PageDown, PageUp | the next, the previous segment |
| `T`, Home, End | to the trigger, the start, the end |
| the strip on top | the whole capture; click or drag in it to move the view |
| click, shift-click | cursor A, B; on the edge next to the pointer, if one is near. Drag a cursor to move it |
| `N`, `P` | cursor A to the next, previous edge of the channel under the pointer |
| Escape | remove the cursors |
| pointing | the pulse under the pointer: its width, period and frequency |

**Decoded data** is drawn over its channel, and listed in a table below:
choose a row to see its item. Find narrows the table to a text in a type
or value, to a text the data spells (`Hello`), or to bytes in a row
(`48 65 6C`).

**Files** (the File menu): the capture as VCD, for GTKWave, PulseView and
others; the display as PNG; the decoded data as CSV; and setups, which
keep the settings, channels, names, triggers, decoders and the view, for
**Load setup** or `logicbridge-gui --setup FILE` (`examples/arduino/setups`
has some). What was set is also kept from one run of the GUI to the next
(`~/.config/logicbridge/session.json`). Ctrl+Q closes the window. The File
menu also has **About LogicBridge**: the version, and a small analyzer
decoding its own name.

### In a browser

```
bin/logicbridge-server --web 8080
```

serves the same interface to browsers at `http://localhost:8080/`, next
to the protocol on port 5027, with the same display, keys, channel menus,
decoded table and PWM outputs. Files are downloads there (PNG, CSV and
setups, the same setup files as the GtkAda GUI's; not VCD), and what was
set is kept in the browser from one visit to the next. A setup file put in
`web/` opens with the page as `http://localhost:8080/?setup=NAME`. Add
`--listen 0.0.0.0` to reach it from other computers, tablets or phones
on a network you trust: there is no password.

![The browser client on the simulated analyzer](docs/images/web-decoded.png)

From the command line, without the server:

```
bin/la-cli info
bin/la-cli capture -r 100M -n 10M -c 0-3 --trigger 0r --pre 20 -o cap.vcd
bin/la-cli pwm 1 1M 25
```

## How it works

[docs/PROTOCOL.md](docs/PROTOCOL.md) is the server's protocol. The
analyzer's own USB protocol was worked out by the sigrok project (the
`kingst-la2016` driver in libsigrok); this is an independent
implementation in Ada from that understanding. Two things were learnt on
the way:

- Some analyzers keep the second byte of their model magic only in the
  EEPROM's backup copy (`0b f4 00 00 0b f4 10 ef`), and are LA2016s whatever
  the box says.
- In streaming mode the analyzer keeps what it samples after the host's
  last read in an internal buffer, which survives a halt and comes out
  first in the next stream; if the stream before had other channels,
  the words it was still filling shift the order of the channels, and a
  stream of a single channel leaves something that shifts the next one
  whatever it is. The analyzer also stops for good once its buffer
  overflows. So a stream here is read without pause by a task of its
  own, halted the moment the last byte is in, preceded by a slow run of
  its channels that pushes out what was left, and never of a single
  channel (a neighbour comes along and is dropped again). Streams work up
  to 100 MHz and about 40 MB/s: 16 channels at 20 MHz, 4 at 50 MHz, 2 at
  100 MHz. Captures into the memory remain the default: they are faster
  (200 MHz), have a trigger, and are exact (see `make check-hw`).

## Licence

MIT, see [LICENSE](LICENSE). The firmware extracted from KingstVIS is
Kingst's and remains under its licence.
