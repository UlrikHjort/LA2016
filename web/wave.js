// The logic display of the browser client, as in the GtkAda GUI: a row
// per channel under a time ruler and an overview of the whole capture,
// drawn from the server's "view" replies.
//
// Rows: the channels that are on, captured or decoded (or all 16).  On a
// label, a click turns the channel on or off for the next capture and a
// right click asks for its menu (onLabelMenu).
//
// On the waveforms: the wheel zooms, dragging pans, a right drag zooms to
// the range dragged over, a right click (or double click) shows
// everything; a click places cursor A (shift-click: B) on the edge next
// to the pointer, if one is near, and a cursor can be dragged; pointing
// shows the pulse under the pointer.  In the overview a click or drag
// moves the view.
//
// Keys, with the pointer in the display: Left Right pan, + - Up Down
// zoom, F everything, T the trigger, Home End, N P cursor A to the next
// or previous edge of the channel under the pointer, Escape removes the
// cursors, Space runs a capture (onRun).
//
// Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.

import { eng, timeText, tickText } from "./util.js";

const LABEL = 142, OVERVIEW = 18, RULER = 26, TOP = OVERVIEW + RULER, SIDE = 8, MAX_ROW = 64;

// The resistor colour code, as on the analyzer's probe wires
const WIRE = ["#8c8c8c", "#996633", "#e63333", "#ff991a", "#f2e633", "#4dd94d",
              "#598cff", "#bf73f2", "#b3b3b3", "#f2f2f2", "#8c8c8c", "#996633",
              "#e63333", "#ff991a", "#f2e633", "#4dd94d"];
const SHADE = "#1a1a21", GRID = "#383842", TEXT = "#d9d9d9", DIM = "#666673";
const TRIGGER = "#ff5959", STOP = "#ffa633", CURSOR = ["#4de6f2", "#f28cf2"], BOX = "#66a6ff";
const FONT = "12px ui-monospace, 'DejaVu Sans Mono', monospace";

export class WaveView {
  constructor(canvas, conn, footer) {
    this.canvas = canvas;
    this.conn = conn;
    this.footer = footer;
    this.enabled = 0x00ff;
    this.triggers = new Array(16).fill("");     // "", "r", "f", "h", "l"
    this.segs = [];                             // a gated capture's: { first, t }
    this.matches = new Array(16).fill("");      // triggers on decoded data
    this.stops = new Array(16).fill("");        // the stop condition, the same way
    this.tags = new Array(16).fill("");
    this.names = new Array(16).fill("");
    this.showAll = false;
    this.rows = [];                              // the channels shown
    this.rowOf = new Array(16).fill(-1);
    this.status = "";
    this.capture = null;
    this.first = 0;                              // the view
    this.span = 1;
    this.shown = null;                           // "view" replies: of the view,
    this.whole = null;                           // and of the whole capture
    this.inFlight = false;
    this.wanted = false;
    this.cursors = [-1, -1];
    this.hoverX = -1;
    this.hoverCh = -1;
    this.pulse = null;                           // under the pointer
    this.pulseOut = false;
    this.pulseWanted = null;
    this.measured = "";
    this.measureKey = "";
    this.decoded = [];
    this.onLabelMenu = null;
    this.onChange = null;
    this.onRun = null;
    this.drag = null;
    this.updateRows();

    canvas.tabIndex = 0;
    new ResizeObserver(() => { this.resize(); }).observe(canvas);
    canvas.addEventListener("wheel", (e) => this.wheel(e), { passive: false });
    canvas.addEventListener("mousedown", (e) => this.press(e));
    window.addEventListener("mousemove", (e) => this.motion(e));
    window.addEventListener("mouseup", (e) => this.release(e));
    canvas.addEventListener("mouseenter", () => canvas.focus({ preventScroll: true }));
    canvas.addEventListener("mouseleave", () => {
      this.hoverX = -1; this.hoverCh = -1; this.pulse = null; this.draw();
    });
    canvas.addEventListener("contextmenu", (e) => e.preventDefault());
    canvas.addEventListener("dblclick", (e) => { if (this.local(e)[0] >= LABEL) this.showAll_(); });
    canvas.addEventListener("keydown", (e) => this.key(e));
  }

  // -- geometry -----------------------------------------------------------

  get width() { return Math.max(1, this.canvas.clientWidth - LABEL - SIDE); }
  get height() { return Math.max(1, this.canvas.clientHeight - TOP); }
  get rowHeight() { return Math.min(MAX_ROW, this.height / this.rows.length); }
  rowY(ch) { return TOP + this.rowHeight * this.rowOf[ch]; }
  sampleX(s) { return LABEL + this.width * (s - this.first) / this.span; }
  xSample(x) { return this.first + this.span * (x - LABEL) / this.width; }
  channelAt(y) {
    const row = Math.floor((y - TOP) / this.rowHeight);
    return y >= TOP && row >= 0 && row < this.rows.length ? this.rows[row] : -1;
  }
  get count() { return this.capture ? this.capture.samples : 0; }
  get rate() { return this.capture ? this.capture.rate : 1; }
  captured(ch) { return ch >= 0 && this.count > 0 && ((this.capture.channels >> ch) & 1) === 1; }
  // Seconds from the trigger (or the start) to sample position s; across a
  // gated capture's gaps, the real time
  timeOf(s) {
    const k = this.segAt(s);
    if (k >= 0) return this.segs[k].t + (s - this.segs[k].first) / this.rate;
    const zero = this.capture && this.capture.trigger_sample !== null
      ? this.capture.trigger_sample : 0;
    return (s - zero) / this.rate;
  }

  // The segment that holds sample position s, by halving; -1 if none
  segAt(s) {
    const g = this.segs;
    if (!g.length) return -1;
    let lo = 0, hi = g.length - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if (g[mid].first <= s) lo = mid; else hi = mid - 1;
    }
    return lo;
  }
  segEnd(k) { return k + 1 < this.segs.length ? this.segs[k + 1].first : this.count; }
  text(seconds) { return timeText(seconds, this.rate); }
  label(ch) { return this.names[ch] || `D${ch}`; }

  // Which channels have rows: those on, captured, decoded or triggering
  updateRows() {
    const used = this.enabled | (this.capture ? this.capture.channels : 0);
    this.rows = [];
    for (let ch = 0; ch < 16; ch++) {
      if (this.showAll || (used >> ch) & 1 || this.tags[ch] || this.triggers[ch] || this.stops[ch]) this.rows.push(ch);
    }
    if (!this.rows.length) this.rows = [...Array(16).keys()];
    this.rowOf.fill(-1);
    this.rows.forEach((ch, row) => { this.rowOf[ch] = row; });
  }

  resize() {
    const r = window.devicePixelRatio || 1;
    this.canvas.width = this.canvas.clientWidth * r;
    this.canvas.height = this.canvas.clientHeight * r;
    this.requestView();
    this.requestOverview();
    this.draw();
  }

  changed() { if (this.onChange) this.onChange(); }

  // -- the capture and its views --------------------------------------------

  setCapture(info, keepView = false) {
    // The view before, from the trigger: kept for a capture as long and
    // as fast, so that what was looked at stays in view, run after run
    const old = this.capture && {
      first: this.first - Math.max(0, this.capture.trigger_sample || 0), span: this.span,
      samples: this.capture.samples, rate: this.capture.rate };
    this.decoded = [];
    this.shown = this.whole = null;
    this.cursors = [-1, -1];
    this.measureKey = "";
    this.pulse = null;
    this.capture = info && typeof info === "object" ? info : null;
    this.segs = [];
    if (this.onSegments) this.onSegments();
    if (this.capture && this.capture.segments > 0) this.fetchSegments(this.capture.id);
    this.inFlight = false;
    this.updateRows();
    if (!this.capture) { this.draw(); return; }
    this.requestOverview();
    if (keepView && old && old.samples === this.capture.samples && old.rate === this.capture.rate) this.showSamples(old.first + Math.max(0, this.capture.trigger_sample || 0), old.span);
    else if (this.capture.stop_sample !== undefined && this.capture.stop_sample !== null) {
      // From the trigger to the stop, with a little before
      const zero = Math.max(0, this.capture.trigger_sample || 0), span = this.capture.samples - zero;
      this.showSamples(zero - span / 10, span * 1.1);
    } else this.showSamples(0, this.capture.samples);
  }

  showSamples(first, span) {
    const total = this.count;
    this.span = Math.max(Math.min(8, total), Math.min(span, total));
    this.first = Math.max(0, Math.min(first, total - this.span));
    this.requestView();
    this.draw();
    this.changed();
  }

  showAll_() { if (this.count) { this.showSamples(0, this.count); this.updateMeasure(); } }
  showRange(first, last) { this.showSamples(first, last - first); }
  centreOn(s) { this.showSamples(s - this.span / 2, this.span); }
  zoomTo(first, last) {
    const span = (last - first) * 12 + 16;
    this.cursors[0] = first;
    this.showSamples((first + last) / 2 - span / 2, span);
  }

  viewRange() {
    const first = Math.max(0, Math.floor(this.first));
    let last = Math.min(this.count, Math.ceil(this.first + this.span));
    if (last <= first) last = Math.min(this.count, first + 1);
    return [first, last];
  }

  static columns(reply, payload) {
    const d = new DataView(payload.buffer, payload.byteOffset, payload.byteLength);
    const n = payload.length / 4;
    const c = { any: new Uint16Array(n), all: new Uint16Array(n),
                first: reply.first, last: reply.last, id: reply.capture };
    for (let j = 0; j < n; j++) {
      c.any[j] = d.getUint16(4 * j, true);
      c.all[j] = d.getUint16(4 * j + 2, true);
    }
    return c;
  }

  async requestView() {
    if (!this.count || !this.conn.isOpen) return;
    if (this.inFlight) { this.wanted = true; return; }
    this.wanted = false;
    const first = Math.max(0, Math.floor(this.first));
    const last = Math.min(this.count, Math.ceil(this.first + this.span) + 1);
    if (first >= last) return;
    const id = this.capture.id;
    this.inFlight = true;
    try {
      const { reply, payload } = await this.conn.request("view", {
        first, last, width: Math.min(last - first, Math.round(this.width)) });
      if (this.capture && reply.capture === id) {
        this.shown = WaveView.columns(reply, payload);
        this.draw();
      }
    } catch (e) { /* the connection went, or the capture changed */ }
    this.inFlight = false;
    if (this.wanted) this.requestView();
  }

  async requestOverview() {
    if (!this.count || !this.conn.isOpen) return;
    try {
      const { reply, payload } = await this.conn.request("view", {
        width: Math.min(this.count, Math.round(this.width)) });
      if (this.capture && reply.capture === this.capture.id) {
        this.whole = WaveView.columns(reply, payload);
        this.draw();
      }
    } catch (e) { /* ignore */ }
  }

  // -- measuring ------------------------------------------------------------

  async updateMeasure() {
    const ch = this.hoverCh;
    if (!this.captured(ch)) { this.measured = ""; this.measureKey = ""; return; }
    const [first, last] = this.viewRange();
    const key = [ch, first, last, this.capture.id].join();
    if (key === this.measureKey) return;
    this.measureKey = key;
    this.measured = "";
    try {
      const { reply: m } = await this.conn.request("measure", { ch, first, last });
      if (key !== this.measureKey) return;
      this.measured = (m.freq ? `${eng(m.freq, "Hz")} on average, ` : "") +
        `${m.rising} rising edges, high ${Math.round(m.duty)} %`;
      this.draw();
    } catch (e) { /* ignore */ }
  }

  // The pulse under the pointer, asked for unless it is the one known
  async updatePulse() {
    const ch = this.hoverCh;
    if (!this.captured(ch) || this.hoverX < 0) { this.pulse = null; return; }
    const at = Math.max(0, Math.min(this.count - 1, Math.floor(this.xSample(this.hoverX))));
    if (this.pulse && this.pulse.ch === ch && at >= this.pulse.first && at < this.pulse.last) return;
    if (this.pulseOut) { this.pulseWanted = true; return; }
    this.pulseOut = true;
    this.pulseWanted = false;
    try {
      const { reply: p } = await this.conn.request("pulse", { ch, at });
      if (this.hoverCh >= 0) {
        let t = `${this.label(p.ch)} ${p.level ? "high" : "low"} ` +
          (p.width ? eng(p.width, "s") : this.segs.length ? "(to the segment's edge)" : "(to the capture's edge)");
        if (p.period) t += `, period ${eng(p.period, "s")} (${eng(p.freq, "Hz")}), high ${Math.round(p.duty)} %`;
        this.pulse = { ch: p.ch, first: p.first, last: p.last, text: t };
        this.draw();
      }
    } catch (e) { /* ignore */ }
    this.pulseOut = false;
    if (this.pulseWanted) this.updatePulse();
  }

  // Move a cursor to the edge next to it, if one is within a few pixels
  async snap(which, ch) {
    if (!this.captured(ch) || this.cursors[which] < 0) return;
    try {
      const { reply: p } = await this.conn.request("pulse", {
        ch, at: Math.min(this.count - 1, Math.round(this.cursors[which])) });
      const here = this.sampleX(this.cursors[which]);
      let best = 8;
      for (const edge of [p.first, p.last]) {
        const d = Math.abs(this.sampleX(edge) - here);
        if (edge > 0 && edge < this.count && d <= best) { best = d; this.cursors[which] = edge; }
      }
      this.draw();
      this.changed();
    } catch (e) { /* ignore */ }
  }

  // Cursor A to the hovered channel's next or previous edge
  async toEdge(dir) {
    const ch = this.hoverCh;
    if (!this.captured(ch)) return;
    const from = Math.max(0, Math.round(this.cursors[0] >= 0 ? this.cursors[0] : this.xSample(this.hoverX)));
    try {
      const { reply } = await this.conn.request("edge", { ch, from, dir });
      if (reply.sample === null) return;
      this.cursors[0] = reply.sample;
      if (reply.sample < this.first || reply.sample > this.first + this.span) this.centreOn(reply.sample);
      this.draw();
      this.changed();
    } catch (e) { /* ignore */ }
  }

  // -- settings -------------------------------------------------------------

  // Conditions as the protocol's text ("0r,3h"), and back: the trigger,
  // and the stop condition the server cuts the capture at
  static conditionText(list) {
    return list.map((c, ch) => c ? `${ch}${c}` : "").filter(Boolean).join(",");
  }

  static parseConditions(list, text) {
    list.fill("");
    for (const part of (text || "").split(",")) {
      const m = /^(\d+)([rfhl])$/.exec(part.trim());
      if (m && +m[1] < 16) list[+m[1]] = m[2];
    }
  }

  trigger() { return WaveView.conditionText(this.triggers); }
  stopOn() { return WaveView.conditionText(this.stops); }

  setTrigger(text) {
    WaveView.parseConditions(this.triggers, text);
    this.updateRows();
    this.draw();
  }

  setStopOn(text) {
    WaveView.parseConditions(this.stops, text);
    this.updateRows();
    this.draw();
  }

  setChannelTrigger(ch, c) { this.setCondition(this.triggers, ch, c); }
  setChannelStop(ch, c) { this.setCondition(this.stops, ch, c); }

  // Only one edge is allowed among the conditions
  setCondition(list, ch, c) {
    if (c === "r" || c === "f") {
      for (let i = 0; i < 16; i++) if (list[i] === "r" || list[i] === "f") list[i] = "";
    }
    list[ch] = c;
    this.updateRows();
    this.draw();
    this.changed();
  }

  setEnabled(mask) { this.enabled = mask; this.updateRows(); this.draw(); }
  setShowAll(on) { this.showAll = on; this.updateRows(); this.draw(); }
  setTag(ch, text) { this.tags[ch] = text; this.updateRows(); this.draw(); }
  setName(ch, name) { this.names[ch] = (name || "").trim().slice(0, 12); this.draw(); this.changed(); }
  setStatus(text) { this.status = text; this.draw(); }
  setMatch(ch, text) { this.matches[ch] = text || ""; this.draw(); }

  setDecoded(items, format) {
    const hex = (v) => v.toString(16).toUpperCase().padStart(v > 255 ? 4 : 2, "0");
    this.decoded = items.map((it) => {
      let label;
      let light = null;                  // a WS2812 LED's colour
      if (it.k === "start") label = "S";
      else if (it.k === "stop") label = "P";
      else if (it.k === "reset") label = it.ack === false ? "RESET, no device" : "RESET";
      else if (it.k === "ack") label = it.ack ? "ACK" : "no ACK";
      else if (it.k === "id") label = "ID " + it.v.toString(16).toUpperCase().padStart(it.v > 0x7ff ? 8 : 3, "0") + (it.rtr ? " RTR" : "");
      else if (it.k === "dlc") label = "DLC " + it.v;
      else if (it.k === "crc") label = "CRC " + it.v.toString(16).toUpperCase().padStart(4, "0");
      else if (it.k === "led") {
        light = "#" + it.v.toString(16).toUpperCase().padStart(6, "0");
        label = light;
      } else {
        const v = it.v;
        label = format === "dec" ? String(v)
          : format === "ascii" && v >= 32 && v <= 126 ? `'${String.fromCharCode(v)}'`
          : format === "ascii" && v === 10 ? "\\n"
          : format === "ascii" && v === 13 ? "\\r" : hex(v);
        if (it.k === "address") label = (it.rw === "r" ? "R " : "W ") + hex(v);
        else if (it.lr) label = (it.lr === "l" ? "L " : "R ") + label;
        if (it.ack === false) label += " NAK";
      }
      return { s: it.s, e: it.e, ch: it.ch, label, light, mark: it.k === "start" || it.k === "stop",
               err: !!it.err || (it.k === "ack" && !it.ack) };
    });
    this.draw();
  }

  // -- drawing --------------------------------------------------------------

  draw(cx = this.canvas.getContext("2d"), scale = window.devicePixelRatio || 1) {
    cx.setTransform(scale, 0, 0, scale, 0, 0);
    const W = this.width, RH = this.rowHeight, H = RH * this.rows.length;
    const full = this.canvas.clientWidth;
    cx.fillStyle = "#121217";
    cx.fillRect(0, 0, full, this.canvas.clientHeight);
    cx.font = FONT;
    cx.textBaseline = "middle";
    cx.textAlign = "left";

    // Rows and labels
    this.rows.forEach((ch, row) => {
      const y = TOP + RH * row, on = (this.enabled >> ch) & 1;
      if (row % 2 === 0) { cx.fillStyle = SHADE; cx.fillRect(0, y, full - SIDE, RH); }
      cx.fillStyle = cx.strokeStyle = on ? WIRE[ch] : DIM;
      cx.lineWidth = 1;
      if (on) cx.fillRect(6, y + RH / 2 - 5, 10, 10); else cx.strokeRect(6.5, y + RH / 2 - 4.5, 9, 9);
      cx.fillStyle = on ? TEXT : DIM;
      const name = this.label(ch);
      cx.fillText(name, 22, y + RH / 2);
      if (this.tags[ch]) {
        const nameW = cx.measureText(name).width;
        cx.font = "10px ui-monospace, monospace"; cx.fillStyle = BOX;
        if (22 + nameW + 6 + cx.measureText(this.tags[ch]).width <= LABEL - (this.stops[ch] ? 50 : 30)) cx.fillText(this.tags[ch], 22 + nameW + 6, y + RH / 2);
        else if (RH >= 28) cx.fillText(this.tags[ch], 22, y + RH / 2 + 11);
        cx.font = FONT;
      }
      // A trigger on decoded data: what it waits for, in red, under the
      // name (or in place of the symbols, in small rows)
      if (this.matches[ch]) {
        let m = "=" + this.matches[ch];
        if (m.length > 10) m = m.slice(0, 9) + "~";
        cx.font = "10px ui-monospace, monospace"; cx.fillStyle = TRIGGER;
        cx.fillText(m, LABEL - 8 - cx.measureText(m).width, RH >= 44 ? y + RH / 2 + 14 : y + RH / 2);
        cx.font = FONT;
      }
      // The trigger condition as a small symbol, and left of it the stop
      // condition
      for (const [t, x0, colour] of [[this.triggers[ch], LABEL - 26, TRIGGER], [this.stops[ch], LABEL - 46, STOP]]) {
        if (!t) continue;
        const lo = y + RH / 2 + 5, hi = y + RH / 2 - 5;
        cx.strokeStyle = colour; cx.lineWidth = 1.5; cx.beginPath();
        if (t === "r") { cx.moveTo(x0, lo); cx.lineTo(x0 + 8, lo); cx.lineTo(x0 + 8, hi); cx.lineTo(x0 + 16, hi); }
        if (t === "f") { cx.moveTo(x0, hi); cx.lineTo(x0 + 8, hi); cx.lineTo(x0 + 8, lo); cx.lineTo(x0 + 16, lo); }
        if (t === "h") { cx.moveTo(x0, hi); cx.lineTo(x0 + 16, hi); }
        if (t === "l") { cx.moveTo(x0, lo); cx.lineTo(x0 + 16, lo); }
        cx.stroke(); cx.lineWidth = 1;
      }
    });

    if (this.count) {
      this.drawOverview(cx, W);
      cx.save();
      cx.beginPath(); cx.rect(LABEL, OVERVIEW, W, RULER + H); cx.clip();
      this.drawRuler(cx, W, H);
      this.drawWaves(cx, W, RH);
      this.drawDecoded(cx, W, RH);
      this.drawJoins(cx, H);
      if (this.pulse && this.pulse.ch === this.hoverCh && this.rowOf[this.pulse.ch] >= 0) {
        const x0 = Math.max(LABEL, this.sampleX(this.pulse.first));
        const x1 = Math.min(LABEL + W, this.sampleX(this.pulse.last));
        const y = Math.floor(this.rowY(this.pulse.ch) + RH * 0.1) + 0.5;
        if (x1 > x0) {
          cx.strokeStyle = "rgba(255,255,255,0.8)"; cx.beginPath();
          cx.moveTo(x0 + 0.5, y + 4); cx.lineTo(x0 + 0.5, y); cx.lineTo(x1 - 0.5, y); cx.lineTo(x1 - 0.5, y + 4);
          cx.stroke();
        }
      }
      if (this.capture.trigger_sample !== null) this.marker(cx, this.capture.trigger_sample, TRIGGER, "T", H);
      if (this.capture.stop_sample !== undefined && this.capture.stop_sample !== null) {
        this.marker(cx, this.capture.stop_sample, STOP, "Stop", H);
      }
      this.cursors.forEach((c, i) => { if (c >= 0) this.marker(cx, c, CURSOR[i], "AB"[i], H); });
      if (this.drag && this.drag.kind === "select" && this.drag.moved) {
        cx.fillStyle = "rgba(102,166,255,0.2)";
        cx.fillRect(Math.min(this.drag.x, this.drag.now), TOP, Math.abs(this.drag.now - this.drag.x), H);
      }
      cx.restore();
    }
    if (this.status) {
      const w = cx.measureText(this.status).width;
      cx.fillStyle = "rgba(18,18,23,0.85)"; cx.fillRect(LABEL + W - w - 8, OVERVIEW + 2, w + 8, 18);
      cx.fillStyle = TRIGGER; cx.fillText(this.status, LABEL + W - w - 2, OVERVIEW + 11);
    }
    this.footer.textContent = this.footerText();
  }

  drawOverview(cx, W) {
    cx.fillStyle = SHADE; cx.fillRect(LABEL, 2, W, OVERVIEW - 4);
    const c = this.whole;
    if (c && c.id === this.capture.id) {
      const n = c.any.length;
      cx.strokeStyle = DIM; cx.beginPath();
      for (let j = 0; j < n; j++) {
        if (c.any[j] & ~c.all[j] & this.capture.channels) {
          const x = Math.floor(LABEL + W * j / n) + 0.5;
          cx.moveTo(x, 5); cx.lineTo(x, OVERVIEW - 5);
        }
      }
      cx.stroke();
    }
    const x0 = LABEL + W * this.first / this.count, w = Math.max(2, W * this.span / this.count);
    cx.fillStyle = "rgba(102,166,255,0.3)"; cx.fillRect(x0, 2, w, OVERVIEW - 4);
    cx.strokeStyle = BOX; cx.strokeRect(Math.floor(x0) + 0.5, 2.5, Math.floor(w), OVERVIEW - 5);
  }

  async fetchSegments(id) {
    try {
      const { payload } = await this.conn.request("segments", {});
      if (this.capture && this.capture.id === id) {
        // 24 bytes each (see the protocol): first, last, start, stop, and
        // where the first sample was in the stream
        const v = new DataView(payload.buffer, payload.byteOffset, payload.byteLength);
        this.segs = [];
        for (let o = 0; o + 24 <= v.byteLength; o += 24) {
          this.segs.push({ first: v.getUint32(o, true), start: v.getUint32(o + 8, true),
                           stop: v.getInt32(o + 12, true),
                           t: Number(v.getBigInt64(o + 16, true)) / this.rate });
        }
        this.draw();
        this.changed();
        if (this.onSegments) this.onSegments();
      }
    } catch (e) { /* the next capture tries again */ }
  }

  // Segment k: its samples, the time of its start, its length from start to
  // stop (-1 if cut off), and the gap since the one before's stop (-1 for
  // the first)
  segment(k) {
    const g = this.segs[k], last = this.segEnd(k);
    const time = this.timeOf(g.start);
    const length = g.stop >= 0 ? (g.stop - g.start) / this.rate : -1;
    let gap = -1;
    if (k > 0) {
      const p = this.segs[k - 1];
      gap = time - this.timeOf(p.stop >= 0 ? p.stop : this.segEnd(k - 1));
    }
    return { first: g.first, last, start: g.start, stop: g.stop, time, length, gap };
  }

  showSegment(k) {
    const size = this.segEnd(k) - this.segs[k].first;
    this.showSamples(this.segs[k].first - size * 0.05, size * 1.1);
  }

  // Ticks segment by segment, each label with the decimals its steps need
  drawRuler(cx, W, H) {
    const span = this.span / this.rate;
    const raw = span / Math.max(2, Math.round(W / 110));
    const decade = Math.pow(10, Math.floor(Math.log10(raw)));
    const step = [1, 2, 5, 10].map((m) => m * decade).find((s) => s >= raw);
    cx.fillStyle = DIM;
    let labelEnd = -1e9;
    const ticks = (a, b) => {
      const t0 = this.timeOf(a), t1 = t0 + (b - a) / this.rate;
      for (let k = Math.ceil(t0 / step); k * step <= t1; k++) {
        const x = Math.floor(this.sampleX(a + (k * step - t0) * this.rate)) + 0.5;
        cx.strokeStyle = GRID; cx.beginPath(); cx.moveTo(x, TOP); cx.lineTo(x, TOP + H); cx.stroke();
        const s = tickText(k * step, step), w = cx.measureText(s).width;
        const xt = Math.max(LABEL, Math.min(LABEL + W - w, x - w / 2));
        if (xt > labelEnd + 8) { cx.fillText(s, xt, TOP - 12); labelEnd = xt + w; }
      }
    };
    const last = this.first + this.span;
    for (let a = this.first; a < last;) {
      const k = this.segAt(a);
      const b = k < 0 ? last : Math.min(last, this.segEnd(k));
      ticks(a, b);
      if (b <= a) break;
      a = b;
    }
  }

  // The joins between a gated capture's segments: a break in every row,
  // and over it the time left out
  drawJoins(cx, H) {
    let k = this.segAt(this.first);
    if (k < 0) return;
    let lastX = -1000;
    for (k++; k < this.segs.length && this.segs[k].first <= this.first + this.span; k++) {
      const x = Math.floor(this.sampleX(this.segs[k].first)) + 0.5;
      if (x - lastX < 6) continue;
      const prev = this.segs[k - 1];
      const gap = this.segs[k].t - (prev.t + (this.segs[k].first - prev.first) / this.rate);
      cx.fillStyle = "#121217"; cx.fillRect(x - 2, TOP, 4, H);
      cx.strokeStyle = DIM; cx.lineWidth = 1; cx.beginPath();
      cx.moveTo(x - 2, TOP); cx.lineTo(x - 2, TOP + H); cx.moveTo(x + 2, TOP); cx.lineTo(x + 2, TOP + H);
      cx.stroke();
      const s = "+" + eng(gap, "s"), w = cx.measureText(s).width;
      if (x - lastX > w + 16) {
        cx.fillStyle = "rgba(18, 18, 23, 0.85)"; cx.fillRect(x + 3, TOP + 1, w + 4, 14);
        cx.fillStyle = TEXT; cx.fillText(s, x + 5, TOP + 12);
      }
      lastX = x;
    }
  }

  drawWaves(cx, W, RH) {
    const c = this.shown;
    if (!c || c.id !== this.capture.id) return;
    const n = c.any.length, span = c.last - c.first;
    for (const ch of this.rows) {
      if (!this.captured(ch)) continue;
      const bit = 1 << ch;
      const yh = Math.floor(this.rowY(ch) + RH * 0.2) + 0.5;
      const yl = Math.floor(this.rowY(ch) + RH * 0.8) + 0.5;
      cx.strokeStyle = cx.fillStyle = WIRE[ch];
      cx.beginPath();
      let prev = -1;
      for (let j = 0; j < n; j++) {
        const x0 = Math.max(LABEL, Math.min(LABEL + W, this.sampleX(c.first + j * span / n)));
        const x1 = Math.max(LABEL, Math.min(LABEL + W, this.sampleX(c.first + (j + 1) * span / n)));
        const state = c.all[j] & bit ? 1 : c.any[j] & bit ? 2 : 0;
        if (x1 <= x0 && state === prev) continue;
        if (state === 2) {
          cx.fillRect(x0, yh, Math.max(1, x1 - x0), yl - yh);
        } else {
          const y = state ? yh : yl;
          if ((prev === 0 || prev === 1) && prev !== state) { cx.moveTo(x0, yh); cx.lineTo(x0, yl); }
          cx.moveTo(x0, y); cx.lineTo(x1, y);
        }
        prev = state;
      }
      cx.stroke();
    }
  }

  drawDecoded(cx, W, RH) {
    for (const it of this.decoded) {
      if (this.rowOf[it.ch] < 0) continue;
      const x0 = this.sampleX(it.s), x1 = this.sampleX(it.e + 1);
      if (x1 < LABEL || x0 > LABEL + W) continue;
      const y = this.rowY(it.ch);
      if (it.mark) {
        cx.fillStyle = "#f2f266";
        cx.beginPath(); cx.arc(x0, y + RH / 2, 3.5, 0, 6.2832); cx.fill();
        if (RH >= 14) cx.fillText(it.label, x0 + 5, y + 7);
        continue;
      }
      const colour = it.err ? "#f24d4d" : BOX, w = Math.max(1, x1 - x0 - 2);
      // See-through, so the waveform shows under it; an LED in its colour
      cx.globalAlpha = it.light ? 0.75 : 0.25; cx.fillStyle = it.light || colour;
      cx.fillRect(x0 + 1, y + 2, w, RH - 4);
      cx.globalAlpha = 0.9; cx.strokeStyle = colour;
      if (w > 3) cx.strokeRect(Math.floor(x0 + 1) + 0.5, Math.floor(y + 2) + 0.5, Math.floor(w), Math.floor(RH - 5));
      cx.globalAlpha = 1;
      const tw = cx.measureText(it.label).width;
      if (x1 - x0 >= tw + 4 && RH >= 14) {
        // Dark on a bright LED
        const v = it.light ? parseInt(it.light.slice(1), 16) : 0;
        const bright = it.light && (0.3 * (v >> 16) + 0.6 * ((v >> 8) & 255) + 0.1 * (v & 255)) / 255 > 0.5;
        cx.fillStyle = bright ? "#000" : "#fff"; cx.fillText(it.label, (x0 + x1 - tw) / 2, y + RH / 2);
      }
    }
  }

  marker(cx, s, colour, name, H) {
    const x = Math.floor(this.sampleX(s)) + 0.5;
    cx.strokeStyle = colour; cx.setLineDash([4, 3]);
    cx.beginPath(); cx.moveTo(x, TOP); cx.lineTo(x, TOP + H); cx.stroke();
    cx.setLineDash([]); cx.fillStyle = colour; cx.fillText(name, x + 3, TOP + 8);
  }

  footerText() {
    if (!this.count) return "No capture yet.  Click a channel label to turn it on or off, right-click it for its trigger, decoder and name; \"All channels\" shows the others.";
    const parts = [];
    const [a, b] = this.cursors;
    if (a >= 0) parts.push(`A ${this.text(this.timeOf(a))}`);
    if (b >= 0) parts.push(`B ${this.text(this.timeOf(b))}`);
    if (a >= 0 && b >= 0 && a !== b) {
      const d = Math.abs(this.timeOf(b) - this.timeOf(a));
      parts.push(`B-A ${this.text(d)} (${eng(1 / d, "Hz")})`);
    }
    if (this.pulse && this.pulse.ch === this.hoverCh) {
      parts.push(this.pulse.text + (this.measured ? `   in view: ${this.measured}` : ""));
    } else if (this.hoverX >= 0) parts.push(`t = ${this.text(this.timeOf(this.xSample(this.hoverX)))}`);
    else if (!parts.length) parts.push("Wheel zooms, drag pans, right drag zooms to a range, right click shows all; click sets cursor A, shift-click B");
    return parts.join("   ");
  }

  // The display as a PNG (a Blob), as it is
  png() {
    const c = document.createElement("canvas");
    c.width = this.canvas.clientWidth;
    c.height = this.canvas.clientHeight;
    this.draw(c.getContext("2d"), 1);
    return new Promise((resolve) => c.toBlob(resolve, "image/png"));
  }

  // -- the mouse and the keys -------------------------------------------------

  local(e) {
    const r = this.canvas.getBoundingClientRect();
    return [e.clientX - r.left, e.clientY - r.top];
  }

  zoom(factor, x) {
    const frac = Math.max(0, Math.min(1, (x - LABEL) / this.width));
    const anchor = this.first + frac * this.span, span = this.span * factor;
    this.showSamples(anchor - frac * span, span);
    this.updateMeasure();
    this.updatePulse();
  }

  wheel(e) {
    if (!this.count) return;
    e.preventDefault();
    this.zoom(e.deltaY < 0 ? 0.8 : 1.25, this.local(e)[0]);
  }

  overviewTo(x) {
    this.centreOn(this.count * Math.max(0, Math.min(1, (x - LABEL) / this.width)));
  }

  press(e) {
    const [x, y] = this.local(e), ch = this.channelAt(y);
    this.canvas.focus({ preventScroll: true });
    if (x < LABEL) {
      if (ch < 0) return;
      if (e.button === 0) { this.enabled ^= 1 << ch; this.updateRows(); this.draw(); this.changed(); }
      else if (e.button === 2 && this.onLabelMenu) this.onLabelMenu(ch, e.clientX, e.clientY);
      return;
    }
    if (!this.count) return;
    this.drag = { x, now: x, first: this.first, moved: false, shift: e.shiftKey, kind: "pan" };
    if (y < OVERVIEW) { this.drag.kind = "view"; this.overviewTo(x); }
    else if (e.button === 0) {
      this.cursors.forEach((c, i) => {
        if (c >= 0 && Math.abs(this.sampleX(c) - x) <= 5) { this.drag.kind = "cursor"; this.drag.which = i; }
      });
    } else if (e.button === 2) this.drag.kind = "select";
    else this.drag = null;
  }

  motion(e) {
    const [x, y] = this.local(e), d = this.drag;
    if (d) {
      d.now = x;
      if (Math.abs(x - d.x) > 3) d.moved = true;
      if (d.kind === "pan" && d.moved) this.showSamples(d.first + (d.x - x) / this.width * this.span, this.span);
      else if (d.kind === "cursor") { this.cursors[d.which] = Math.max(0, Math.min(this.count, Math.round(this.xSample(x)))); this.draw(); }
      else if (d.kind === "view") this.overviewTo(x);
      else this.draw();
      return;
    }
    if (e.target !== this.canvas) return;
    this.hoverX = x >= LABEL && x <= LABEL + this.width && y >= TOP ? x : -1;
    const ch = this.hoverX >= 0 ? this.channelAt(y) : -1;
    if (ch !== this.hoverCh) { this.hoverCh = ch; this.updateMeasure(); }
    this.updatePulse();
    this.draw();
  }

  release(e) {
    const d = this.drag;
    if (!d) return;
    this.drag = null;
    const [x, y] = this.local(e);
    if (d.kind === "pan" && !d.moved) {
      const which = d.shift ? 1 : 0;
      this.cursors[which] = Math.max(0, Math.min(this.count, Math.round(this.xSample(x))));
      this.snap(which, this.channelAt(y));
      this.changed();
    } else if (d.kind === "pan") this.updateMeasure();
    else if (d.kind === "cursor") { this.snap(d.which, this.channelAt(y)); this.changed(); }
    else if (d.kind === "select") {
      if (d.moved) this.showSamples(this.xSample(Math.min(d.x, x)), Math.abs(this.xSample(x) - this.xSample(d.x)));
      else this.showSamples(0, this.count);
      this.updateMeasure();
    }
    this.draw();
  }

  key(e) {
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    const k = e.key.length === 1 ? e.key.toLowerCase() : e.key;
    if (k === " ") { e.preventDefault(); if (this.onRun) this.onRun(); return; }
    if (!this.count) return;
    const centre = this.hoverX >= 0 ? this.hoverX : LABEL + this.width / 2;
    if (k === "ArrowLeft") this.showSamples(this.first - this.span * 0.2, this.span);
    else if (k === "ArrowRight") this.showSamples(this.first + this.span * 0.2, this.span);
    else if (k === "ArrowUp" || k === "+" || k === "=") this.zoom(0.5, centre);
    else if (k === "ArrowDown" || k === "-") this.zoom(2, centre);
    else if (k === "f") this.showSamples(0, this.count);
    else if (k === "t") { if (this.capture.trigger_sample !== null) this.centreOn(this.capture.trigger_sample); }
    else if ((k === "PageDown" || k === "PageUp") && this.segs.length) {
      // To the next or the previous segment
      e.preventDefault();
      const here = this.segAt(this.first + this.span / 2);
      const j = k === "PageDown" ? Math.min(this.segs.length - 1, here + 1) : Math.max(0, here - 1);
      const size = this.segEnd(j) - this.segs[j].first;
      this.showSamples(this.segs[j].first - size * 0.05, size * 1.1);
    } else if (k === "Home") this.showSamples(0, this.span);
    else if (k === "End") this.showSamples(this.count, this.span);
    else if (k === "n") this.toEdge("next");
    else if (k === "p") this.toEdge("previous");
    else if (k === "Escape") { this.cursors = [-1, -1]; this.draw(); this.changed(); }
    else return;
    e.preventDefault();
    this.updateMeasure();
    this.updatePulse();
  }
}
