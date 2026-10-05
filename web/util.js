// Numbers for display, as in the GtkAda GUI: 1.00 ms, 10.0 MHz
// Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.

const PREFIXES = ["p", "n", "µ", "m", "", "k", "M", "G"];

// X with an SI prefix and unit, to three significant digits
export function eng(x, unit) {
  const a = Math.abs(x);
  if (a < 1e-15) return `0 ${unit}`;
  let power = Math.max(-4, Math.min(3, Math.floor(Math.log10(a) / 3)));
  let m = x / Math.pow(1000, power);
  if (Math.abs(m) >= 999.5 && power < 3) { power++; m = x / Math.pow(1000, power); }
  const decimals = Math.abs(m) >= 99.95 ? 0 : Math.abs(m) >= 9.995 ? 1 : 2;
  return `${m.toFixed(decimals)} ${PREFIXES[power + 4]}${unit}`;
}

// A time with the capture's resolution, as the GtkAda GUI shows it:
// "20.5123 ms" at 10 MHz
export function timeText(seconds, rate) {
  const a = Math.abs(seconds);
  if (a < 1e-12) return "0 s";
  const [scale, unit] = a >= 1 ? [1, "s"] : a >= 1e-3 ? [1e3, "ms"] : a >= 1e-6 ? [1e6, "µs"] : [1e9, "ns"];
  const decimals = Math.max(0, Math.min(6, Math.ceil(Math.log10(rate / scale))));
  return `${(seconds * scale).toFixed(decimals)} ${unit}`;
}

// A ruler's label, with the decimals its steps need: "130.005 ms"
export function tickText(seconds, step) {
  const a = Math.max(Math.abs(seconds), step);
  const [scale, unit] = a >= 1 ? [1, "s"] : a >= 1e-3 ? [1e3, "ms"] : a >= 1e-6 ? [1e6, "µs"] : [1e9, "ns"];
  if (Math.abs(seconds) < step / 1000) return `0 ${unit}`;
  const decimals = Math.max(0, Math.min(9, Math.ceil(-Math.log10(step * scale) - 1e-9)));
  return `${(seconds * scale).toFixed(decimals)} ${unit}`;
}
