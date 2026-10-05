// The browser client of logicbridge-server: the controls, the channel
// menus with their triggers, names and decoders, the decoded table,
// setups and the session, the PWM outputs, and the server's events.
// WaveView (wave.js) is the display.
//
// Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.

import { Connection } from "./conn.js";
import { WaveView } from "./wave.js";
import { eng } from "./util.js";
import { AboutBox } from "./about.js";

const $ = (id) => document.getElementById(id);

const RATES = [1e3, 2e3, 5e3, 10e3, 20e3, 50e3, 100e3, 200e3, 500e3, 1e6, 2e6,
               5e6, 10e6, 20e6, 25e6, 50e6, 100e6, 200e6];
const DEPTHS = [10e3, 100e3, 1e6, 2e6, 5e6, 10e6, 20e6, 50e6, 100e6, 200e6];
// Thresholds for the usual logic levels: half the supply
const LOGIC = [["General 1.6 V", 1.6], ["5 V CMOS", 2.5], ["3.3 V CMOS", 1.65],
               ["2.5 V CMOS", 1.25], ["1.8 V CMOS", 0.9], ["1.2 V CMOS", 0.6]];
const MAX_ROWS = 20000;     // of the decoded table: more would make it slow
const SESSION = "logicbridge.session";

for (const r of RATES) $("rate").add(new Option(eng(r, "Hz"), r));
for (const d of DEPTHS) {
  $("samples").add(new Option(d >= 1e6 ? `${d / 1e6} M` : `${d / 1e3} k`, d));
}
for (const [name, volts] of LOGIC) $("logic").add(new Option(name, volts));
$("logic").add(new Option("Other", ""));
$("rate").value = 10e6;
$("samples").value = 1e6;

function say(text) { $("status").textContent = text; }

const conn = new Connection(onEvent, (up) => {
  $("connection").textContent = up ? "connected" : "not connected";
  $("connection").className = "connection " + (up ? "up" : "down");
});
const wave = new WaveView($("wave"), conn, $("footer"));
const allChannels = () => [...Array(16).keys()];
const about = new AboutBox();
window.logicbridge = { wave, conn, about };     // for the console, and the tests

// -- the threshold and its presets -------------------------------------------

$("logic").onchange = () => { if ($("logic").value) $("threshold").value = $("logic").value; };
function thresholdChanged() {
  const v = Number($("threshold").value);
  const match = LOGIC.find(([, volts]) => Math.abs(volts - v) < 0.005);
  $("logic").value = match ? match[1] : "";
}
$("threshold").onchange = thresholdChanged;

$("all-channels").onchange = () => wave.setShowAll($("all-channels").checked);

// -- decoders: one per channel, the one carrying the data --------------------

const decoders = new Array(16).fill(null);   // their "decode" requests
const results = new Array(16).fill(null);    // their items
let rows = [];                               // all items, in order of time

// A protocol as people write it: "onewire" is 1-Wire
const protocolName = (p) => p === "onewire" ? "1-Wire" : p.toUpperCase();
const tag = (req) => protocolName(req.protocol) + (req.role ? " " + req.role : "");
const WITH_CH = ["uart", "onewire", "can", "ws2812"];
const dataChannel = (req) =>
  WITH_CH.includes(req.protocol) ? req.ch : req.protocol === "i2c" ? req.sda : req.data;
const hex = (v) => v.toString(16).toUpperCase().padStart(v > 0xffff ? 8 : v > 255 ? 4 : 2, "0");

// An item as the table and the CSV file show it
function row(it) {
  const data = it.k === "data";
  let text = data && it.v >= 32 && it.v <= 126 ? String.fromCharCode(it.v)
    : data && it.v === 13 ? "\\r" : data && it.v === 10 ? "\\n" : "";
  if (it.ack === false) text += (text ? "  " : "") + (it.k === "reset" ? "no device answered" : "not acknowledged");
  if (it.err) text += (text ? "  " : "") + `${it.err} error`;
  return { first: it.s, last: it.e, ch: it.ch, value: it.v === undefined ? -1 : it.v,
           kind: it.k + (it.n !== undefined ? ` ${it.n}` : "") + (it.ext ? " extended" : "")
                      + (it.rtr ? " remote" : "")
                      + (it.rw ? (it.rw === "r" ? " read" : " write") : "")
                      + (it.lr ? (it.lr === "l" ? " left" : " right") : ""),
           hex: it.v === undefined ? "" : it.k === "led" ? it.v.toString(16).toUpperCase().padStart(6, "0") : hex(it.v),
           text, data };
}

// The rows the search finds: those with the text in their type, value or
// text, and those of a run of data on one channel that spells it, as
// characters ("Hello") or as hex bytes ("48 65 6C")
function search() {
  const query = $("find").value.trim(), q = query.toLowerCase();
  for (const r of rows) {
    r.found = !q || `${r.kind} ${r.hex} ${r.text}`.toLowerCase().includes(q);
  }
  if (q.length < 2) return;
  const bytes = /^([0-9a-f]{2}\s*){2,}$/i.test(query)
    ? query.replace(/\s/g, "").match(/../g).map((b) => String.fromCharCode(parseInt(b, 16))).join("") : "";
  for (const ch of allChannels()) {
    const run = rows.filter((r) => r.ch === ch && r.data);
    const chars = run.map((r) => String.fromCharCode(r.value % 256)).join("");
    for (const [text, pattern] of [[chars.toLowerCase(), q], [chars, bytes]]) {
      if (!pattern) continue;
      for (let at = text.indexOf(pattern); at >= 0; at = text.indexOf(pattern, at + 1)) {
        for (let k = at; k < at + pattern.length; k++) run[k].found = true;
      }
    }
  }
}

function fillTable() {
  search();
  const found = rows.filter((r) => r.found);
  const body = $("decoded-rows");
  body.replaceChildren(...found.slice(0, MAX_ROWS).map((r) => {
    const tr = document.createElement("tr");
    for (const cell of [wave.text(wave.timeOf(r.first)), wave.label(r.ch), r.kind, r.hex, r.text]) {
      tr.appendChild(document.createElement("td")).textContent = cell;
    }
    tr.onclick = () => {
      for (const other of body.querySelectorAll(".chosen")) other.classList.remove("chosen");
      tr.classList.add("chosen");
      wave.zoomTo(r.first, r.last + 1);
    };
    return tr;
  }));
  $("decoded-count").textContent =
    (found.length === rows.length ? `${rows.length} items` : `${found.length} of ${rows.length} items`) +
    (found.length > MAX_ROWS ? `; the first ${MAX_ROWS} listed` : "") + ".  Choose one to see it.";
  $("decoded").hidden = rows.length === 0;
}

function showDecoded() {
  const items = results.flatMap((r) => r || []);
  wave.setDecoded(items, $("format").value);
  rows = items.map(row).sort((a, b) => a.first - b.first);
  fillTable();
}

$("find").oninput = fillTable;

// -- a gated capture's segments ----------------------------------------------

const MAX_SEGMENT_ROWS = 20000;

function fillSegments() {
  const n = wave.segs.length;
  const body = $("segments-rows");
  const rowsOut = [];
  for (let k = 0; k < Math.min(n, MAX_SEGMENT_ROWS); k++) {
    const s = wave.segment(k);
    const tr = document.createElement("tr");
    for (const cell of [k + 1, wave.text(s.time), s.length >= 0 ? wave.text(s.length) : "(cut off)",
                        s.gap >= 0 ? wave.text(s.gap) : ""]) {
      tr.appendChild(document.createElement("td")).textContent = cell;
    }
    tr.onclick = () => {
      for (const other of body.querySelectorAll(".chosen")) other.classList.remove("chosen");
      tr.classList.add("chosen");
      wave.showSegment(k);
    };
    rowsOut.push(tr);
  }
  body.replaceChildren(...rowsOut);
  $("segments-count").textContent = `${n} segments` +
    (n > MAX_SEGMENT_ROWS ? `; the first ${MAX_SEGMENT_ROWS} listed` : "") + ".  Choose one to see it.";
  $("segments").hidden = n === 0;
}

function segmentsCsv() {
  const lines = ["segment,first_sample,last_sample,start_sample,stop_sample,start_s,length_s,gap_s"];
  for (let k = 0; k < wave.segs.length; k++) {
    const s = wave.segment(k);
    lines.push([k + 1, s.first, s.last - 1, s.start, s.stop >= 0 ? s.stop : "", s.time,
                s.length >= 0 ? s.length : "", s.gap >= 0 ? s.gap : ""].join(","));
  }
  return lines.join("\n") + "\n";
}

wave.onSegments = fillSegments;

let running = Promise.resolve();

// Decode the capture with the channels' decoders, one at a time
function runDecoders(channels) {
  running = running.then(async () => {
    const summary = [];
    for (const ch of channels) {
      const req = decoders[ch];
      if (!req) continue;
      try {
        const { reply } = await conn.request("decode", req);
        results[ch] = reply.items;
        summary.push(`D${ch} ${tag(req)}: ${reply.items.length}${reply.truncated ? "+" : ""}`);
      } catch (e) {
        results[ch] = null;
        summary.push(`D${ch}: ${e.message}`);
      }
      showDecoded();
    }
    if (summary.length) say(`Decoded ${summary.join(", ")} items`);
  });
}

// A trigger on decoded data: the channel, and what to find, as text or as
// hex values ("41 72 64", "0x123")
let match = null;                            // { ch, text, hex }

function matchValues(m) {
  if (!m.hex) return [...m.text].map((c) => c.charCodeAt(0));
  const words = m.text.split(/[\s,]+/).filter(Boolean);
  const values = words.map((w) => /^(0x)?[0-9a-f]+$/i.test(w) ? parseInt(w.replace(/^0x/i, ""), 16) : NaN);
  return values.some(isNaN) ? [] : values;
}

function matchRequest() {
  if (!match || !decoders[match.ch]) return undefined;
  const values = matchValues(match);
  return values.length ? { decoder: decoders[match.ch], values } : undefined;
}

function setMatch(m) {
  match = m && matchValues(m).length ? m : null;
  if (m && !match) say(`Not hex values: ${m.text}`);
  for (const ch of allChannels()) wave.setMatch(ch, match && match.ch === ch ? match.text : "");
  saveSession();
}

function askMatch(ch) {
  const dialog = $("match-dialog");
  $("match-title").textContent = `Trigger on D${ch}'s decoded data`;
  $("match-input").value = match && match.ch === ch ? match.text : "";
  $("match-hex").value = match && match.ch === ch && match.hex ? "1" : "";
  dialog.returnValue = "";
  dialog.onclose = () => {
    if (dialog.returnValue === "ok" && $("match-input").value) {
      setMatch({ ch, text: $("match-input").value, hex: !!$("match-hex").value });
    }
  };
  dialog.showModal();
  $("match-input").select();
}

// The channels the decoders use: always captured
function usedChannels() {
  let mask = 0;
  for (const req of decoders) {
    if (!req) continue;
    for (const name of ["ch", "sda", "scl", "clk", "data", "cs", "bclk", "ws"]) {
      if (Number.isInteger(req[name]) && req[name] >= 0 && req[name] < 16) mask |= 1 << req[name];
    }
  }
  return mask;
}

function setDecoder(ch, req) {
  if (!req && match && match.ch === ch) setMatch(null);
  decoders[ch] = req;
  results[ch] = null;
  wave.setTag(ch, req ? tag(req) : "");
  showDecoded();
  if (req && wave.count) runDecoders([ch]);
  saveSession();
}

// -- the decoder dialog ------------------------------------------------------

const channelOptions = (selected, none = false) =>
  (none ? `<option value="-1"${selected < 0 ? " selected" : ""}>none</option>` : "") +
  allChannels().map((c) => `<option value="${c}"${c === selected ? " selected" : ""}>D${c}</option>`).join("");

const choice = (items, selected) =>
  items.map((i) => `<option${String(i) === String(selected) ? " selected" : ""}>${i}</option>`).join("");

function askDecoder(ch, protocol) {
  const old = decoders[ch] && decoders[ch].protocol === protocol ? decoders[ch] : {};
  const near = (k) => ch >= k ? ch - k : ch + k;
  const v = (name, dflt) => old[name] !== undefined ? old[name] : dflt;
  const line = (label, html) => `<label>${label}</label>${html}`;
  let html = "";
  if (protocol === "uart") {
    html = line("RX", `<span>D${ch}</span>`) +
      line("Baud rate", `<input name="baud" type="number" min="1" value="${v("baud", 115200)}">`) +
      line("Data bits", `<input name="bits" type="number" min="5" max="9" value="${v("bits", 8)}">`) +
      line("Parity", `<select name="parity">${choice(["none", "even", "odd"], v("parity", "none"))}</select>`) +
      line("Stop bits", `<select name="stop">${choice([1, 1.5, 2], v("stop", 1))}</select>`) +
      line("", `<label><input name="inverted" type="checkbox"${v("inverted", false) ? " checked" : ""}> Inverted (idle low)</label>`);
  } else if (protocol === "i2c") {
    html = line("SDA", `<span>D${ch}</span>`) +
      line("SCL", `<select name="scl">${channelOptions(v("scl", near(1)))}</select>`);
  } else if (protocol === "spi") {
    html = line("Data", `<span>D${ch}</span>`) +
      line("Data line", `<select name="role">${choice(["MOSI", "MISO"], v("role", "MOSI"))}</select>`) +
      line("Clock", `<select name="clk">${channelOptions(v("clk", near(1)))}</select>`) +
      line("Chip select", `<select name="cs">${channelOptions(v("cs", -1), true)}</select>`) +
      line("Chip select active", `<select name="cs_active">${choice(["low", "high"], v("cs_active", "low"))}</select>`) +
      line("Data read on", `<select name="edge">${choice(["rising", "falling"], v("edge", "rising"))}</select>`) +
      line("Bits per word", `<input name="width" type="number" min="4" max="32" value="${v("width", 8)}">`) +
      line("", `<label><input name="msb_first" type="checkbox"${v("msb_first", true) ? " checked" : ""}> MSB first</label>`);
  } else if (protocol === "onewire") {
    html = line("Data", `<span>D${ch}</span>`) +
      line("", `<span>Standard speed: a low of up to 15 µs is a 1</span>`);
  } else if (protocol === "can") {
    html = line("CAN RX or TX", `<span>D${ch}</span>`) +
      line("Bit rate", `<input name="bitrate" type="number" min="1" list="can-rates" value="${v("bitrate", 500000)}">` +
           `<datalist id="can-rates">${[125000, 250000, 500000, 800000, 1000000].map((r) => `<option value="${r}">`).join("")}</datalist>`);
  } else if (protocol === "ws2812") {
    html = line("Data", `<span>D${ch}</span>`) +
      line("Colour order", `<select name="order">${choice(["grb", "rgb"], v("order", "grb"))}</select>`);
  } else {
    html = line("Data", `<span>D${ch}</span>`) +
      line("Bit clock", `<select name="bclk">${channelOptions(v("bclk", near(2)))}</select>`) +
      line("Word select", `<select name="ws">${channelOptions(v("ws", near(1)))}</select>`) +
      line("Bits per sample", `<input name="width" type="number" min="4" max="32" value="${v("width", 16)}">`) +
      line("Format", `<select name="format">${choice(["i2s", "left"], v("format", "i2s"))}</select>`);
  }
  $("decoder-title").textContent = `Decode D${ch} as ${protocolName(protocol)}`;
  $("decoder-fields").innerHTML = html;
  const dialog = $("decoder-dialog");
  dialog.returnValue = "";
  dialog.onclose = () => {
    if (dialog.returnValue !== "ok") return;
    const req = { protocol };
    for (const el of $("decoder-fields").querySelectorAll("[name]")) {
      const n = el.name;
      if (el.type === "checkbox") req[n] = el.checked;
      else if (["baud", "bits", "width", "clk", "scl", "cs", "bclk", "ws", "stop", "bitrate"].includes(n)) req[n] = Number(el.value);
      else req[n] = el.value;
    }
    if (WITH_CH.includes(protocol)) req.ch = ch;
    else if (protocol === "i2c") req.sda = ch;
    else req.data = ch;
    if (req.cs !== undefined && req.cs < 0) { delete req.cs; delete req.cs_active; }
    setDecoder(ch, req);
  };
  dialog.showModal();
}

function askName(ch) {
  const dialog = $("name-dialog");
  $("name-title").textContent = `Name of D${ch}`;
  $("name-input").value = wave.names[ch];
  dialog.returnValue = "";
  dialog.onclose = () => {
    if (dialog.returnValue !== "ok") return;
    wave.setName(ch, $("name-input").value);
    fillTable();
  };
  dialog.showModal();
  $("name-input").select();
}

// -- menus -------------------------------------------------------------------

function popup(x, y, build) {
  const menu = $("menu");
  menu.innerHTML = "";
  build((text, marked, action) => {
    const d = document.createElement("div");
    d.textContent = (marked ? "● " : "    ") + text;
    d.style.whiteSpace = "pre";
    d.onclick = () => { menu.hidden = true; action(); };
    menu.appendChild(d);
  }, () => menu.appendChild(document.createElement("hr")));
  menu.hidden = false;
  menu.style.left = Math.min(x, window.innerWidth - menu.offsetWidth - 4) + "px";
  menu.style.top = Math.min(y, window.innerHeight - menu.offsetHeight - 4) + "px";
}

document.addEventListener("mousedown", (e) => {
  if (!$("menu").contains(e.target) && e.target !== $("file")) $("menu").hidden = true;
});

const TRIGGERS = [["", "No trigger"], ["r", "Trigger on rising edge"],
                  ["f", "Trigger on falling edge"], ["h", "Trigger while high"],
                  ["l", "Trigger while low"]];

const STOPS = [["", "Do not stop on this channel"], ["r", "Stop on rising edge"],
               ["f", "Stop on falling edge"], ["h", "Stop when high"], ["l", "Stop when low"]];

wave.onLabelMenu = (ch, x, y) => popup(x, y, (item, line) => {
  for (const [c, text] of TRIGGERS) item(text, wave.triggers[ch] === c, () => wave.setChannelTrigger(ch, c));
  item("Stop the capture  ▸", wave.stops[ch] !== "", () => popup(x, y, (item) => {
    for (const [c, text] of STOPS) item(text, wave.stops[ch] === c, () => wave.setChannelStop(ch, c));
  }));
  line();
  item("Name ...", false, () => askName(ch));
  line();
  const current = decoders[ch] ? decoders[ch].protocol : "";
  for (const p of ["uart", "i2c", "spi", "i2s", "onewire", "can", "ws2812"]) {
    item(`Decode as ${protocolName(p)} ...`, current === p, () => askDecoder(ch, p));
  }
  if (current) { line(); item(`Remove the ${protocolName(current)} decoder`, false, () => setDecoder(ch, null)); }
  if (current) {
    line();
    item("Trigger on decoded data ...", !!(match && match.ch === ch), () => askMatch(ch));
    if (match && match.ch === ch) item("No trigger on decoded data", false, () => setMatch(null));
  }
});

function download(name, blob) {
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob);
  a.download = name;
  a.click();
  URL.revokeObjectURL(a.href);
}

const names = () => Object.fromEntries(wave.names.map((n, ch) => [ch, n]).filter(([, n]) => n));

function csv() {
  const quoted = (s) => `"${String(s).replace(/"/g, '""')}"`;
  const lines = ["time_s,first_sample,last_sample,channel,type,value_hex,value,text"];
  for (const r of rows) {
    if (r.found) {
      lines.push([wave.timeOf(r.first), r.first, r.last, quoted(wave.label(r.ch)), quoted(r.kind),
                  r.hex, r.value >= 0 ? r.value : "", quoted(r.text)].join(","));
    }
  }
  return lines.join("\n") + "\n";
}

$("file").onclick = () => {
  const r = $("file").getBoundingClientRect();
  popup(r.left, r.bottom + 2, (item) => {
    item("Save the display as PNG", false, async () => download("capture.png", await wave.png()));
    item("Save decoded data as CSV", false, () => download("decoded.csv", new Blob([csv()], { type: "text/csv" })));
    item("Save setup", false, () => download("setup.json",
      new Blob([JSON.stringify(currentSetup(), null, 2) + "\n"], { type: "application/json" })));
    item("Save segments as CSV", false, () => {
      if (!wave.segs.length) { say("The capture has no segments"); return; }
      download("segments.csv", new Blob([segmentsCsv()], { type: "text/csv" }));
    });
    item("Load setup ...", false, () => $("setup-file").click());
    item("About LogicBridge", false, () => about.open());
  });
};

// -- capturing ---------------------------------------------------------------

let repeating = false;   // capturing again and again, until Stop

async function run() {
  if ($("run").disabled) return;
  if (!wave.enabled) { say("Turn on at least one channel: click its label"); return; }
  $("run").disabled = true;
  repeating = $("repeat").checked;
  do {
    try {
      await conn.request("capture", {
        rate: Number($("rate").value), samples: Number($("samples").value),
        channels: wave.enabled | usedChannels(), threshold: Number($("threshold").value),
        pre: Number($("pre").value), trigger: wave.trigger(), stop_on: wave.stopOn(), stream: $("stream").checked, gate: $("gate").checked,
        match: matchRequest() });
    } catch (e) {
      say(`Capture failed: ${e.message}`);
      wave.setStatus("");
      repeating = false;
    }
    if (repeating && $("repeat").checked) {
      await new Promise((resolve) => setTimeout(resolve, 150));   // the display, the decoders
    }
  } while (repeating && $("repeat").checked);
  repeating = false;
  $("run").disabled = false;
}

$("run").onclick = run;
wave.onRun = run;
$("stop").onclick = () => { repeating = false; conn.request("stop").catch(() => {}); };
$("format").onchange = () => { showDecoded(); saveSession(); };
$("remove-decoders").onclick = () => { for (const ch of allChannels()) setDecoder(ch, null); };

// -- the PWM outputs ---------------------------------------------------------

for (const n of [1, 2]) {
  const box = $(`pwm${n}`);
  const [on, freq, duty] = ["input[type=checkbox]", ".freq", ".duty"].map((s) => box.querySelector(s));
  const send = () => conn.request("pwm", { ch: n, on: on.checked, freq: Number(freq.value), duty: Number(duty.value) })
    .then(() => say(`PWM${n} ${on.checked ? `${eng(Number(freq.value), "Hz")}, ${duty.value} %` : "off"}`))
    .catch((e) => say(`PWM${n}: ${e.message}`));
  on.onchange = send;
  freq.onchange = duty.onchange = () => { if (on.checked) send(); };
}

// -- setups (the same JSON files as the GtkAda GUI's) and the session ---------

let pendingView = null;

function currentSetup() {
  const setup = {
    rate: Number($("rate").value), samples: Number($("samples").value),
    threshold: Number($("threshold").value), pre: Number($("pre").value),
    stream: $("stream").checked, gate: $("gate").checked, channels: wave.enabled, trigger: wave.trigger(), stop_on: wave.stopOn(),
    format: $("format").value, decoders: decoders.filter(Boolean), names: names(), match,
    all_channels: $("all-channels").checked, repeat: $("repeat").checked };
  if (wave.count) {
    const [first, last] = wave.viewRange();
    const t = wave.capture.trigger_sample;
    setup.view = t !== null ? { first: first - t, last: last - t, relative: "trigger" } : { first, last };
  }
  return setup;
}

const nearest = (values, x) => values.reduce((a, b) => Math.abs(b - x) < Math.abs(a - x) ? b : a);

function applySetup(s) {
  if (s.rate !== undefined) $("rate").value = nearest(RATES, s.rate);
  if (s.samples !== undefined) $("samples").value = nearest(DEPTHS, s.samples);
  if (s.threshold !== undefined) { $("threshold").value = s.threshold; thresholdChanged(); }
  if (s.pre !== undefined) $("pre").value = s.pre;
  if (s.stream !== undefined) $("stream").checked = s.stream;
  if (s.gate !== undefined) $("gate").checked = s.gate;
  if (s.channels !== undefined) wave.setEnabled(s.channels);
  if (s.trigger !== undefined) wave.setTrigger(s.trigger);
  if (s.stop_on !== undefined) wave.setStopOn(s.stop_on);
  if (s.format !== undefined) $("format").value = s.format;
  if (s.names) for (const ch of allChannels()) wave.names[ch] = s.names[ch] || "";
  if (s.all_channels !== undefined) { $("all-channels").checked = s.all_channels; wave.setShowAll(s.all_channels); }
  if (s.repeat !== undefined) $("repeat").checked = s.repeat;
  if (s.decoders) {
    for (const ch of allChannels()) { decoders[ch] = null; results[ch] = null; wave.setTag(ch, ""); }
    for (const req of s.decoders) {
      const ch = dataChannel(req);
      if (ch >= 0 && ch < 16) { decoders[ch] = req; wave.setTag(ch, tag(req)); }
    }
  }
  setMatch(s.match || null);
  pendingView = s.view || null;
  wave.draw();
}

// The session: kept in this browser, and there again at the next visit
let sessionReady = false;
function saveSession() {
  if (!sessionReady) return;
  try { localStorage.setItem(SESSION, JSON.stringify(currentSetup())); } catch (e) { /* no storage */ }
}
for (const id of ["rate", "samples", "threshold", "logic", "pre", "stream", "gate", "all-channels", "repeat"]) {
  $(id).addEventListener("change", saveSession);
}
wave.onChange = saveSession;

// Show the setup's view (kept for the next capture unless this is it)
function captureShown(isNew) {
  if (pendingView && wave.count) {
    const zero = pendingView.relative === "trigger" && wave.capture.trigger_sample !== null
      ? wave.capture.trigger_sample : 0;
    wave.showRange(zero + pendingView.first, zero + pendingView.last);
    if (isNew) pendingView = null;
  }
  results.fill(null);
  showDecoded();
  runDecoders(allChannels());
}

$("setup-file").onchange = async () => {
  const file = $("setup-file").files[0];
  if (!file) return;
  try {
    applySetup(JSON.parse(await file.text()));
    say(`Loaded the setup ${file.name}`);
    captureShown(false);
    saveSession();
  } catch (e) {
    say(`Cannot read the setup ${file.name}`);
  }
  $("setup-file").value = "";
};

// A setup in the address: ?setup=NAME loads NAME.json from the server's
// web directory; without one, the session as it was left
const setupName = new URLSearchParams(location.search).get("setup");
let startSetup = null;
let greeted = false;
if (setupName && /^[\w-]+$/.test(setupName)) {
  fetch(`${setupName}.json`).then((r) => r.ok ? r.json() : null).then((s) => {
    if (!s) return;
    if (greeted) { applySetup(s); if (wave.count) captureShown(false); }
    else startSetup = s;
  }).catch(() => {});
} else {
  try { startSetup = JSON.parse(localStorage.getItem(SESSION)); } catch (e) { /* none */ }
}

// -- the server's events -----------------------------------------------------

// Where the capture stopped, for the status line
function stopText(c) {
  if (c.segments > 0) return ` in ${c.segments} segments, over ${eng(c.stream_seconds, "s")}`;
  if (c.stop_sample !== undefined && c.stop_sample !== null) {
    const t = c.trigger_sample !== null ? c.trigger_sample : 0;
    return `, stopped ${eng((c.stop_sample - t) / c.rate, "s")} after the ${t > 0 ? "trigger" : "start"}`;
  }
  return c.stop_on ? "; the stop condition was not met" : "";
}

function onEvent(message) {
  if (message.event === "hello") {
    const m = message.model;
    about.setVersion(message.version);
    $("title").textContent = `LogicBridge - ${m.name}${message.source === "sim" ? " (simulated)" : ""}`;
    document.title = $("title").textContent;
    say(`Connected: ${m.name}, ${eng(m.max_rate, "Hz")}, made ${m.made}`);
    wave.setCapture(message.capture);
    greeted = true;
    if (startSetup) { applySetup(startSetup); startSetup = null; }
    sessionReady = true;
    if (message.capture) captureShown(false);
    if (message.busy === "capture") wave.setStatus("capturing ...");
  } else if (message.event === "progress" && message.searching) {
    wave.setStatus(`looking for the decoded data, ${eng(message.seconds, "s")} ...`);
  } else if (message.event === "progress") {
    wave.setStatus(`${message.segments} segments in ${eng(message.seconds, "s")} ...`);
  } else if (message.event === "capturing") {
    wave.setStatus(message.match ? "looking for the decoded data ..."
      : message.gate ? "looking for segments ..."
      : message.trigger ? "waiting for trigger ..." : "capturing ...");
    say(`Capturing ${message.samples} samples at ${eng(message.rate, "Hz")}`);
  } else if (message.event === "capture") {
    const c = message.capture;
    wave.setStatus("");
    wave.setCapture(c, true);
    say(`Captured ${c.samples} samples at ${eng(c.rate, "Hz")}${c.trigger_sample !== null ? ", triggered" : ""}${stopText(c)}`);
    captureShown(true);
  } else if (message.event === "capture_failed") {
    wave.setStatus("");
  }
}
