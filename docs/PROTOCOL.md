# LogicBridge protocol, version 1

`logicbridge-server` owns the logic analyzer and serves it over TCP to any
number of clients at once: the GUI, scripts and browsers can work side by
side. Any program that speaks this protocol can use the analyzer.

```
logicbridge-server [--sim] [-f FIRMWARE_DIR]
                   [--port 5027] [--listen 127.0.0.1]
                   [--web PORT [--web-root DIR]]
```

`--sim` runs against a simulated analyzer instead of the real one, for
developing and testing clients without hardware. Its signals are fixed
and known (`src/kingst-simulator.ads`):

| Channel | Signal                                                       |
|---------|--------------------------------------------------------------|
| D0      | 1 kHz square wave, 50 %                                      |
| D1      | UART 115200 8N1, "Hello from LogicBridge!" CR LF, repeated   |
| D2, D3  | I2C SCL, SDA at 100 kHz: write 00 AF to 3Ch, read 12 34 from 48h |
| D4 .. D7 | SPI SCK, MOSI, MISO, CS at 1 MHz, mode 0 (the clock high a fifth of the time): MOSI 9F 00 00 00, MISO FF EF 40 18 |
| D9 .. D11 | I2S bit clock, word select, data: 48 kHz, 16-bit stereo; frame N carries left 1000h + N, right 8000h + N |
| D8      | 10 kHz, 25 % high                                            |
| D12     | 1-Wire every 10 ms: a reset and presence, Read ROM (33), the ROM code 28 0A 1B 2C 3D 4E 5F AC |
| D13     | CAN at 250 kbit/s every 2 ms: identifier 123h with CA FE, then extended 1ABCDEFh with 01 02 03 |
| D14     | WS2812 every 1 ms: four LEDs, FF0000, 00FF00, 0000FF, 123456 (as RGB) |

The Arduino program in `examples/arduino` makes the same signals on the
same channels, on real hardware.

The server listens on 127.0.0.1 unless `--listen` says otherwise. The
protocol has no authentication; only expose it on a network you trust.

## Framing

Every message in either direction is one JSON object on one line, ended by
`\n`. A message from the server that carries binary data has a `"bytes": N`
member; exactly N raw bytes follow its newline, then the next message
starts.

Client messages are requests. Server messages are either replies or events.

```
client -> server   {"id": 7, "cmd": "measure", "ch": 0}
server -> client   {"id": 7, "ok": true, "freq": 1000.0, ...}
server -> client   {"id": 8, "ok": false, "error": "ch must be a channel, 0 .. 15"}
server -> client   {"event": "capture", "capture": {...}}
```

- `id` is chosen by the client and copied into the reply.
- Every request gets exactly one reply, sent to the client that made it.
  Most are answered at once, in the order received. `capture`, `pwm`
  and `pins` use the analyzer and are answered when it is done; in the
  meantime other requests (including `stop`) are answered as usual.
- Events have no `id` and may arrive between replies at any time.
- A value that does not exist (a frequency of a flat line, no trigger)
  is `null`.
- Unknown members in a request are ignored; unknown `cmd` values get an
  error reply. Clients must ignore unknown members and events, so the
  protocol can grow.

Over the WebSocket at `ws://HOST:PORT/ws` (with `--web PORT`) the messages
are the same, one per WebSocket message: a JSON object as a text message,
and a payload as the binary message after it.

## Samples and channels

A capture is a sequence of samples, numbered from 0. A sample holds all
16 inputs as a 16-bit value, bit N being channel DN. Channels not
captured read as 0. Sample ranges are given as `first` (included) and
`last` (not included); where they are optional, the default is the whole
capture. Times are in seconds, rates in Hz.

Channel sets are 16-bit masks: `"channels": 5` is D0 and D2.

A trigger is text: a comma-separated list of a channel number and a
condition letter, `r` rising, `f` falling, `h` high, `l` low. `"0r,3h"`
triggers when D0 rises while D3 is high. At most one channel may have an
edge. `""` is no trigger.

## The capture

The server keeps one capture, shared by all clients: the most recent.
Its description, as in replies and events:

| member           | meaning                                            |
|------------------|----------------------------------------------------|
| `id`             | counts captures since the server started           |
| `rate`           | samples per second                                 |
| `samples`        | number of samples                                  |
| `channels`       | the channels captured (a mask)                     |
| `threshold`      | input threshold, V                                 |
| `trigger`        | the trigger, as text                               |
| `trigger_sample` | where the trigger is, or `null`                    |
| `stop_on`        | the stop condition, as text (`""` for none)        |
| `stop_sample`    | where the stop condition was met, or `null`        |
| `segments`       | a gated capture's number of segments, 0 for others |
| `stream_seconds` | a gated capture's length of stream, s              |

## Events

| event            | when, and members                                        |
|------------------|----------------------------------------------------------|
| `hello`          | on connecting: `protocol` (1), `version`, `source` (`"usb"` or `"sim"`), `client` (a number), `model`, `capture` (or `null`), `busy` |
| `capturing`      | a capture started, by any client: `rate`, `samples`, `channels`, `trigger`, `stop_on`, `gate`, `match` (true when it triggers on decoded data) |
| `progress`       | twice a second during a gated capture: `samples` kept so far, `segments` found, `seconds` of stream; during a search for decoded data: `searching` (true) and `seconds` |
| `capture`        | a new capture is ready: `capture`                        |
| `capture_failed` | a capture ended without samples                          |

`model` has `name` (`"LA2016"`), `channels`, `max_rate`, `memory_gbit`
(0 for models that can only stream) and `made` (the manufacturing date,
`"2025-05"`). `busy` is what the analyzer is doing: `""`, `"capture"`,
`"pwm"` or `"pins"`.

## Requests

### status

The reply has `model`, `capture` and `busy`, as in `hello`.

### capture

| member      | default   |                                               |
|-------------|-----------|-----------------------------------------------|
| `rate`      | 1e6       | samples per second, up to the model's maximum; the analyzer uses its base clock divided by a whole number, and the reply says the rate used |
| `samples`   | 1000000   | 16 .. 200 000 000                             |
| `channels`  | 65535     | a mask                                        |
| `threshold` | 1.6       | input threshold, V (-4 .. 4)                  |
| `trigger`   | `""`      | see above                                     |
| `pre`       | 10        | percent of the samples before the trigger     |
| `timeout`   | 0         | seconds to wait for the trigger, on top of the time the samples themselves take; 0 = until `stop` |
| `stop_on`   | `""`      | a stop condition, written as a trigger: the capture ends where it is first met after the trigger (or the first sample), and a tenth as many samples again are kept after that (at least 16). The analyzer only starts on a condition, so the server finds this one in the samples: a capture into memory runs its full length and is then cut; a stream is watched as it arrives and halted at once. Its channels are always captured. |
| `gate`      | false     | a gated capture: stream, and keep every stretch from where `trigger` is met to where `stop_on` is met next, one after the other, as **segments** (see below). Both are needed; the server tests them on the samples. It ends when `samples` are full, at `stop`, after `duration` or after `max_segments`. At most 100 MHz, as streams. |
| `margin`    | 100 µs    | gated: samples kept before each start and after each stop, 0 .. 1048576 (by default 100 µs worth, at least 32; enough for the UART decoder to see the line idle before a frame at 115200 baud) |
| `duration`  | 0         | gated: seconds to stream; 0 = until `samples` are full or `stop` |
| `max_segments` | 0      | gated: end after this many segments; 0 = no limit |
| `match`     | none      | trigger on decoded data: `{"decoder": {a decode request}, "values": [the values]}`. The capture streams; the server decodes as it goes and the trigger is where the decoder finds the values one after the other (data bytes, I2C addresses, CAN identifiers, WS2812 colours; 1 .. 64 of them), at the first sample of the first; `pre` percent come before it. `trigger` and `gate` are not used; `stop_on` is; `duration` ends a search that finds nothing, and the capture is then the newest samples, without a trigger. The decoder's channels are always captured. |
| `stream`    | false     | stream over USB instead of capturing into the analyzer's memory: no trigger, at most 100 MHz, and about 40 MB/s (16 channels at 20 MHz, 4 at 50 MHz) |

Captures into the analyzer's memory, then reads it back. The reply comes
when the capture is complete, with `capture`; every client also gets the
`capturing` and `capture` events. Only one capture runs at a time; a
second request gets `"busy: capture"`.

### stop

Ends a running capture: what was captured so far becomes the capture,
and its request is answered. Replies at once.

### view

| member  |                                              |
|---------|----------------------------------------------|
| `first`, `last` | the samples to show (optional)       |
| `width` | columns wanted                               |

For drawing: the samples summarised in `width` columns of equal width
(fewer if there are fewer samples; the reply's `width` says how many).
The payload is 4 bytes per column: which channels are high somewhere in
it, and which are high all through it, both as 16-bit masks, least
significant byte first. A channel in neither is low all through; one in
the first only changes in the column. The reply also has `first`, `last`
and `capture` (the capture's `id`). Any view of any capture is quick.

### samples

`first`, `last` (optional; at most 1 000 000 samples). The payload is the
samples, 2 bytes each, least significant byte first.

### measure

`ch`, and optionally `first`, `last`. The reply, for that channel over
those samples:

| member                      |                                         |
|-----------------------------|-----------------------------------------|
| `rising`, `falling`         | counts of edges                         |
| `duty`                      | percent of the samples that are high    |
| `freq`                      | from the first to the last rising edge, or `null` |
| `period_min`, `period_max`  | between rising edges, s                 |
| `high_min`, `high_max`      | complete high pulses, s                 |
| `low_min`, `low_max`        | complete low pulses, s                  |

### pulse

`ch`, `at` (a sample). The pulse at that sample: the run of samples around
it during which the channel keeps its level. However long the run, this
is quick.

| member          |                                                     |
|-----------------|-----------------------------------------------------|
| `level`         | 0 or 1                                              |
| `first`, `last` | the run's samples; `first` is 0 or `last` the capture's end where the capture cuts the run short |
| `width`         | its length, s; `null` if it is cut short            |
| `period`        | with the run after it (or, at the capture's end, the one before): one high and one low, s |
| `freq`, `duty`  | 1 / `period`, and the high run's share of it, percent |

### edge

`ch`, `from` (a sample), `dir` (`"next"`, the default, or `"previous"`).
The reply's `sample` is the first sample after the channel's next change
after `from`, or of its last change before `from`; `null` if there is
none.

### decode

`protocol`, its members, and optionally `first`, `last`:

| protocol | members                                                        |
|----------|----------------------------------------------------------------|
| `uart`   | `ch`, `baud`, `bits` (8), `parity` (`"none"`, `"even"`, `"odd"`), `stop` (1, 1.5 or 2), `inverted` (false), `msb_first` (false) |
| `i2c`    | `scl`, `sda`                                                   |
| `spi`    | `clk`, `data`, `edge` (`"rising"`: data is read on the rising edge), `width` (8), `msb_first` (true), `inverted` (false), `timeout` (samples; 0 = automatic), `cs` (a chip select channel, optional), `cs_active` (`"low"`) |
| `i2s`    | `bclk`, `ws`, `data`, `width` (16; 4 .. 32 bits a sample), `format` (`"i2s"`: Philips, the data a bit after the word select changes; `"left"`: left-justified), `edge` (`"rising"`) |
| `onewire` | `ch`; standard speed, a sample rate of 500 kHz or more        |
| `can`    | `ch` (the controller's RX or TX, high recessive), `bitrate` (500000) |
| `ws2812` | `ch`, `order` (`"grb"`, the usual, or `"rgb"`); 4 MHz or more  |

The reply has `items`, in order of time, and `truncated` (true if there
were more than 100 000). An SPI reply also has `timeout`, the pause (in
samples) that ends a word. Each item:

| member | meaning                                                      |
|--------|--------------------------------------------------------------|
| `k`    | `"data"`, `"address"` (I2C), `"start"`, `"stop"` (I2C, and a CAN frame's start and end), `"reset"` (1-Wire; a WS2812 latch), `"id"`, `"dlc"`, `"crc"`, `"ack"` (CAN), `"led"` (WS2812) |
| `ch`   | the channel carrying the data                                |
| `s`, `e` | its first and last sample                                  |
| `v`    | the value: data, I2C addresses (7 bits), CAN identifiers (11 or 29 bits), lengths and CRCs, WS2812 colours as RRGGBB |
| `ext`, `rtr` | CAN identifiers: 29 bits; a remote frame             |
| `n`    | WS2812: the LED's place in the chain, from 0                 |
| `rw`   | I2C addresses: `"r"` or `"w"`                                |
| `lr`   | I2S: `"l"` or `"r"`, the left or right sample                |
| `ack`  | I2C and CAN: whether it was acknowledged; 1-Wire resets: whether a device answered |
| `err`  | if wrong: `"parity"`, `"framing"` (UART; a CAN end of frame), `"stuff"` (CAN: a sixth equal bit), `"crc"` (CAN) |

Decoding starts where the bus is known to be idle, so a capture that
starts in the middle of a frame does not give a wrong item: a UART line
must have been idle for a whole frame, an SPI clock quiet for longer than
the timeout, a CAN bus recessive for 11 bits. I2C starts at the first
start condition, 1-Wire at the first reset, WS2812 at the first latch. With a chip select
channel, SPI words start when it becomes active instead, and the clock is
ignored while it is inactive; `timeout` is then 0.

### pwm

`ch` (1 or 2), `on`, `freq` (1 .. 20e6 Hz, default 1000), `duty` (0 .. 100,
default 50). Drives the analyzer's PWM outputs. They keep running after
the server ends.

### pins

The reply's `pins` is the inputs' current levels, a mask.

### save

`path`, and optionally `first`, `last`, and `names`: names for channels,
as `{"1": "TX", "3": "SDA"}` (a channel without one is D0 .. D15). Writes
the samples as a VCD file on the server's computer; a gated capture with
its real times (the lines keep their last level through the gaps).

### segments

A gated capture's segments. The reply's `count` is how many (at most a
million; `truncated` if there were more), and the payload is 24 bytes for
each, in order, all least significant byte first:

| bytes | |
|-------|---|
| 0 .. 3   | its first sample in the capture (unsigned) |
| 4 .. 7   | the sample after its last (unsigned); the next segment's first |
| 8 .. 11  | where the start condition was met (unsigned) |
| 12 .. 15 | where the stop condition was met (signed); -1 if the capture ended first |
| 16 .. 23 | where its first sample was in the stream, in samples from the first segment's start condition (signed) |

So the time of sample `i` in segment `k` is `(at[k] + i - first[k]) /
rate` seconds from the first start condition, where `trigger_sample`
points. In Python: `struct.iter_unpack("<IIIiq", payload)`.

### Gated captures

The segments of a gated capture follow each other in its samples, but
between them the stream went on. Every request that looks at the samples
keeps to the segments: `decode` decodes each by itself, `measure` counts
edges, pulses and periods within them (and its `freq` averages over
them), `pulse` ends a run at the edge of its segment, and `edge` steps
over the joins. `view` and `samples` give the samples as they are.
