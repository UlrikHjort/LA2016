// The About box: the name, the version, who made it and the licence, over a
// small analyzer screen with an animation of what the program does: signals
// flow through, one of them a UART line that really carries the text
// "LogicBridge" (a start bit, eight data bits, lowest first, a stop bit),
// and as each byte passes the decoder's line its letter appears under it.
// The same as the GTK GUI's About box.
//
// Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.

const $ = (id) => document.getElementById(id);

const MESSAGE = "LogicBridge";
const FRAME_BITS = 10;               // start, 8 data, stop
const PAUSE_BITS = 14;
const SENT_BITS = MESSAGE.length * FRAME_BITS;
const ROUND_BITS = SENT_BITS + PAUSE_BITS;

const BIT_WIDTH = 9;                 // pixels
const SPEED = 11;                    // bits a second, flowing to the left
const DECODE_AT = 0.74;              // the decoder's line, across the screen
const FRAME_MS = 33;                 // about 30 frames a second

const mod = (n, m) => ((n % m) + m) % m;

// The UART line during bit n: idle high, and for each character a low start
// bit, its eight bits from the lowest, a high stop bit
function uart(n) {
  const b = mod(n, ROUND_BITS);
  if (b >= SENT_BITS) return true;
  const c = MESSAGE.charCodeAt(Math.floor(b / FRAME_BITS)), k = b % FRAME_BITS;
  return k === 0 ? false : k === 9 ? true : ((c >> (k - 1)) & 1) === 1;
}

// The clock: a period a bit (two steps a bit)
const clock = (n) => mod(n, 2) === 1;

// Low while a message is sent
const frame = (n) => mod(n, ROUND_BITS) >= SENT_BITS;

// A pulse every four bits (eight steps a bit), its width drifting
function pwm(n) {
  const period = 32;
  const duty = 0.5 + 0.38 * Math.sin(Math.floor(n / period) * 0.37);
  return mod(n, period) < duty * period;
}

// The probe wires' colours, as in the display
const rgba = ([r, g, b], a = 1) => `rgba(${r}, ${g}, ${b}, ${a})`;
const YELLOW = [242, 230, 51], GREEN = [77, 217, 77], BLUE = [89, 140, 255];
const VIOLET = [191, 115, 242], BOX = [102, 166, 255], RED = [255, 89, 89], DIM = [115, 115, 128];

export class AboutBox {
  constructor() {
    this.dialog = $("about");
    this.canvas = $("about-screen");
    this.timer = null;
    // Close, Escape, or a click outside the box
    this.dialog.addEventListener("close", () => this.stop());
    this.dialog.addEventListener("click", (e) => {
      if (e.target === this.dialog) this.dialog.close();
    });
  }

  // The server's version, from its hello
  setVersion(version) {
    $("about-version").textContent = version ? "Version " + version : "";
  }

  open() {
    this.dialog.showModal();
    this.started = performance.now();
    this.draw();
    this.timer = setInterval(() => this.draw(), FRAME_MS);
  }

  stop() {
    clearInterval(this.timer);
    this.timer = null;
  }

  draw() {
    const canvas = this.canvas;
    const dpr = window.devicePixelRatio || 1;
    const w = canvas.clientWidth, h = canvas.clientHeight;
    if (w === 0) return;
    canvas.width = Math.round(w * dpr);
    canvas.height = Math.round(h * dpr);
    const g = canvas.getContext("2d");
    g.setTransform(dpr, 0, 0, dpr, 0, 0);
    const t = (performance.now() - this.started) / 1000;
    // The bit at the screen's left edge; the first round starts just off
    // the right edge, so that the flow comes in
    const pos = SPEED * t - w / BIT_WIDTH;
    const row = h / 5;
    const xDecode = Math.floor(w * DECODE_AT) + 0.5;
    const xOf = (bit) => (bit - pos) * BIT_WIDTH;

    g.fillStyle = "#121217";
    g.fillRect(0, 0, w, h);
    g.font = "11px ui-monospace, 'DejaVu Sans Mono', monospace";

    // Every other row a shade lighter, as in the display
    g.fillStyle = "#1a1a21";
    g.fillRect(0, row, w, row);
    g.fillRect(0, row * 3, w, row);

    // A line of steps steps a bit, in row r, with a glow: wide and faint
    // under narrow and bright
    const wave = (r, steps, level, colour, name) => {
      const yHigh = row * r + row * 0.25, yLow = row * r + row * 0.75;
      const first = Math.floor(pos * steps) - 1;
      const last = first + Math.floor(w / BIT_WIDTH * steps) + 3;
      let was = level(first);
      g.beginPath();
      g.moveTo(xOf(first / steps), was ? yHigh : yLow);
      for (let n = first + 1; n <= last; n++) {
        const x = xOf(n / steps), now = level(n);
        g.lineTo(x, was ? yHigh : yLow);
        if (now !== was) g.lineTo(x, now ? yHigh : yLow);
        was = now;
      }
      for (const [width, alpha] of [[6, 0.12], [3, 0.25], [1.3, 1]]) {
        g.lineWidth = width;
        g.strokeStyle = rgba(colour, alpha);
        g.stroke();
      }
      // The row's name, on a patch of the background
      g.fillStyle = "rgba(18, 18, 23, 0.8)";
      g.fillRect(0, yHigh - 3, 8 + 7 * name.length, 14);
      g.fillStyle = rgba(colour);
      g.fillText(name, 4, yHigh + 8);
    };
    g.lineJoin = "round";
    wave(0, 2, clock, YELLOW, "CLK");
    wave(1, 1, uart, GREEN, "TX");
    wave(3, 1, frame, VIOLET, "CS");
    wave(4, 8, pwm, BLUE, "PWM");

    // The decoder's line, and under TX the bytes that have passed it, each
    // a box from its start bit to its stop bit with its letter
    g.lineWidth = 1;
    g.strokeStyle = rgba(DIM);
    g.setLineDash([2, 3]);
    g.beginPath();
    g.moveTo(xDecode, row);
    g.lineTo(xDecode, row * 3);
    g.stroke();
    g.setLineDash([]);

    const roundFirst = Math.floor(pos / ROUND_BITS) - 1;
    for (let round = roundFirst; round <= roundFirst + 2; round++) {
      for (let i = 0; i < MESSAGE.length; i++) {
        const bit = round * ROUND_BITS + i * FRAME_BITS;
        const x0 = xOf(bit), x1 = xOf(bit + FRAME_BITS);
        // Appears as its stop bit passes the line
        const shown = Math.max(0, Math.min(1, (xDecode - x1) / 16 + 1));
        if (x1 > 0 && x0 < w && shown > 0) {
          g.fillStyle = rgba(BOX, 0.25 * shown);
          g.strokeStyle = rgba(BOX, 0.9 * shown);
          g.fillRect(x0 + 1, row * 2 + 5, x1 - x0 - 2, row - 10);
          g.strokeRect(x0 + 1, row * 2 + 5, x1 - x0 - 2, row - 10);
          g.fillStyle = `rgba(255, 255, 255, ${shown})`;
          g.font = "15px ui-monospace, 'DejaVu Sans Mono', monospace";
          g.fillText(MESSAGE[i], (x0 + x1) / 2 - 4.5, row * 2.5 + 5);
          g.font = "11px ui-monospace, 'DejaVu Sans Mono', monospace";
        }
      }
      // The trigger: where the frame begins
      const x = Math.floor(xOf(round * ROUND_BITS)) + 0.5;
      if (x > 0 && x < w) {
        g.strokeStyle = g.fillStyle = rgba(RED);
        g.setLineDash([4, 3]);
        g.beginPath();
        g.moveTo(x, 0);
        g.lineTo(x, h);
        g.stroke();
        g.setLineDash([]);
        g.fillText("T", x + 3, 11);
      }
    }

    g.fillStyle = rgba(DIM);
    g.fillText("UART 8N1", w - 66, row * 2.5 + 4);
    g.strokeStyle = "#383842";
    g.strokeRect(0.5, 0.5, w - 1, h - 1);
  }
}
