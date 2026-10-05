/* ***************************************************************************
 *              LogicBridge Examples - Arduino 1-Wire, WS2812 and CAN
 *
 *           Copyright (C) 2026 By Ulrik Hørlyk Hjort
 *
 * Permission is hereby granted, free of charge, to any person obtaining
 * a copy of this software and associated documentation files (the
 * "Software"), to deal in the Software without restriction, including
 * without limitation the rights to use, copy, modify, merge, publish,
 * distribute, sublicense, and/or sell copies of the Software, and to
 * permit persons to whom the Software is furnished to do so, subject to
 * the following conditions:
 *
 * The above copyright notice and this permission notice shall be
 * included in all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
 * EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
 * MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
 * NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
 * LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
 * OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
 * WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
 * ***************************************************************************
 */

/*
 * Three more buses, made in software, for LogicBridge's decoders:
 *
 * D9 (analyzer D0): 1-Wire at standard speed, the Uno playing both the
 *   master and a DS18B20 temperature sensor: a reset and the sensor's
 *   presence, Skip ROM (CC), Read Scratchpad (BE) and the nine bytes of
 *   the scratchpad (25.0625 degrees, then its CRC); then a reset, Read
 *   ROM (33) and the sensor's ROM code with its CRC.
 *
 * D10 (analyzer D7): eight WS2812 LEDs at 800 kHz, the colours of a
 *   palette, turned by one LED each frame.
 *
 * D3 (analyzer D8): CAN at 125 kbit/s, as on a controller's TX pin (high
 *   recessive): a standard frame, identifier 0C1h, data N, ~N, CA, FE
 *   (N counting frames); an extended frame, 18DAF110h, data 02 01 0C; and
 *   a remote frame, 7DFh.  Each is acknowledged, but every sixteenth
 *   standard frame (N mod 16 = 15) has a wrong CRC, and is not.
 *
 * Interrupts stay off: the timing is counted in clock cycles.
 */

#include <avr/interrupt.h>
#include <avr/io.h>
#include <stdint.h>
#include <util/delay.h>

/* -- 1-Wire, on PB1 ------------------------------------------------- */

#define OW_LOW()  (PORTB &= ~_BV (PB1))
#define OW_HIGH() (PORTB |= _BV (PB1))

static void ow_reset (void) {
  OW_LOW ();  _delay_us (480);      /* the master's reset */
  OW_HIGH (); _delay_us (70);
  OW_LOW ();  _delay_us (120);      /* the sensor's presence */
  OW_HIGH (); _delay_us (290);
}

/* A time slot of 70 us, lowest bit first: a 1 is a low of 6 us, a 0 of
   60 us; reads look the same on the wire */
static void ow_byte (uint8_t b) {
  for (uint8_t i = 0; i < 8; i++, b >>= 1) {
    if (b & 1) {
      OW_LOW ();  _delay_us (6);
      OW_HIGH (); _delay_us (64);
    } else {
      OW_LOW ();  _delay_us (60);
      OW_HIGH (); _delay_us (10);
    }
  }
}

/* Dallas CRC-8 (x^8 + x^5 + x^4 + 1) */
static uint8_t crc8 (const uint8_t *p, uint8_t n) {
  uint8_t c = 0;
  while (n--) {
    uint8_t b = *p++;
    for (uint8_t i = 0; i < 8; i++, b >>= 1) {
      uint8_t mix = (c ^ b) & 1;
      c >>= 1;
      if (mix)
        c ^= 0x8C;
    }
  }
  return c;
}

static void one_wire (void) {
  static const uint8_t scratch[8] = { 0x91, 0x01, 0x4B, 0x46, 0x7F, 0xFF, 0x0C, 0x10 };
  static const uint8_t rom[7] = { 0x28, 0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F };
  ow_reset ();
  ow_byte (0xCC);
  ow_byte (0xBE);
  for (uint8_t i = 0; i < 8; i++)
    ow_byte (scratch[i]);
  ow_byte (crc8 (scratch, 8));
  _delay_us (200);
  ow_reset ();
  ow_byte (0x33);
  for (uint8_t i = 0; i < 7; i++)
    ow_byte (rom[i]);
  ow_byte (crc8 (rom, 7));
}

/* -- WS2812, on PB2 -------------------------------------------------- */

/* Bytes out at 800 kHz, 20 cycles a bit: high for 7 cycles (0.44 us)
   for a 0, 15 (0.94 us) for a 1 */
static void ws_send (const uint8_t *p, uint16_t count) {
  uint8_t hi = PORTB | _BV (PB2), lo = PORTB & ~_BV (PB2);
  uint8_t next = lo, bit = 8, byte = *p++;
  __asm__ volatile (
    "1:\n\t"
    "out  %[port], %[hi]\n\t"       /* 1   T=1  high */
    "sbrc %[byte], 7\n\t"           /* 1-2           */
    "mov  %[next], %[hi]\n\t"       /* 0-1  T=3      */
    "dec  %[bit]\n\t"               /* 1    T=4      */
    "nop\n\t"                       /* 1    T=5      */
    "nop\n\t"                       /* 1    T=6      */
    "out  %[port], %[next]\n\t"     /* 1    T=7  low for a 0 */
    "mov  %[next], %[lo]\n\t"       /* 1    T=8      */
    "breq 2f\n\t"                   /* 1-2  T=9      */
    "rol  %[byte]\n\t"              /* 1    T=10     */
    "rjmp .+0\n\t"                  /* 2    T=12     */
    "nop\n\t"                       /* 1    T=13     */
    "nop\n\t"                       /* 1    T=14     */
    "out  %[port], %[lo]\n\t"       /* 1    T=15 low for a 1 */
    "rjmp .+0\n\t"                  /* 2    T=17     */
    "nop\n\t"                       /* 1    T=18     */
    "rjmp 1b\n\t"                   /* 2    T=20     */
    "2:\n\t"                        /*      T=10     */
    "ldi  %[bit], 8\n\t"            /* 1    T=11     */
    "ld   %[byte], %a[ptr]+\n\t"    /* 2    T=13     */
    "nop\n\t"                       /* 1    T=14     */
    "out  %[port], %[lo]\n\t"       /* 1    T=15     */
    "nop\n\t"                       /* 1    T=16     */
    "sbiw %[count], 1\n\t"          /* 2    T=18     */
    "brne 1b\n\t"                   /* 2    T=20     */
    /* hi and lo as in-out operands too: as inputs only, the compiler may
       give lo the same register as next, which starts out equal to it */
    : [byte] "+r" (byte), [bit] "+d" (bit), [next] "+r" (next),
      [count] "+w" (count), [ptr] "+e" (p), [hi] "+r" (hi), [lo] "+r" (lo)
    : [port] "I" (_SFR_IO_ADDR (PORTB)));
}

static void ws2812 (uint8_t turn) {
  static const uint8_t palette[8][3] = {   /* R, G, B */
    { 0xFF, 0x00, 0x00 }, { 0xFF, 0x80, 0x00 }, { 0xFF, 0xFF, 0x00 },
    { 0x00, 0xFF, 0x00 }, { 0x00, 0xFF, 0xFF }, { 0x00, 0x00, 0xFF },
    { 0x80, 0x00, 0xFF }, { 0x20, 0x20, 0x20 } };
  uint8_t wire[24];
  for (uint8_t i = 0; i < 8; i++) {
    const uint8_t *c = palette[(i + turn) & 7];
    wire[3 * i] = c[1];                /* the wire's order: G, R, B */
    wire[3 * i + 1] = c[0];
    wire[3 * i + 2] = c[2];
  }
  ws_send (wire, sizeof wire);
  PORTB &= ~_BV (PB2);
  _delay_us (100);                     /* the latch */
}

/* -- CAN, on PD3 ----------------------------------------------------- */

static uint8_t bits[160];               /* a frame on the wire, a bit each */
static uint8_t n_bits;

/* The frame's bits before stuffing, and the CRC over them */
static uint8_t raw[130];
static uint8_t n_raw;

static void put (uint32_t v, uint8_t n) {
  while (n--)
    raw[n_raw++] = (v >> n) & 1;
}

static uint16_t crc15 (void) {
  uint16_t c = 0;
  for (uint8_t i = 0; i < n_raw; i++) {
    uint8_t top = (c >> 14) & 1;
    c = (c << 1) & 0x7FFF;
    if (top != raw[i])
      c ^= 0x4599;
  }
  return c;
}

static void can_frame (uint32_t id, uint8_t extended, uint8_t remote,
                       const uint8_t *data, uint8_t dlc, uint8_t corrupt) {
  n_raw = 0;
  put (0, 1);                           /* start of frame */
  if (extended) {
    put (id >> 18, 11);
    put (1, 1);                         /* SRR */
    put (1, 1);                         /* IDE */
    put (id & 0x3FFFF, 18);
    put (remote, 1);
    put (0, 2);                         /* r1, r0 */
  } else {
    put (id, 11);
    put (remote, 1);
    put (0, 1);                         /* IDE */
    put (0, 1);                         /* r0 */
  }
  put (dlc, 4);
  if (!remote)
    for (uint8_t i = 0; i < dlc; i++)
      put (data[i], 8);
  put (crc15 () ^ (corrupt ? 0x0001 : 0), 15);

  /* Stuffed: after five equal bits, one of the other level */
  uint8_t run = 0, last = 1;
  n_bits = 0;
  for (uint8_t i = 0; i < n_raw; i++) {
    bits[n_bits++] = raw[i];
    if (raw[i] == last)
      run++;
    else {
      last = raw[i];
      run = 1;
    }
    if (run == 5) {
      last = !raw[i];
      bits[n_bits++] = last;
      run = 1;
    }
  }
  bits[n_bits++] = 1;                   /* CRC delimiter */
  bits[n_bits++] = corrupt ? 1 : 0;     /* acknowledged, unless bad */
  for (uint8_t i = 0; i < 8; i++)       /* delimiter, end of frame */
    bits[n_bits++] = 1;

  /* Out, a bit every 128 cycles (8 us), timed by timer 1 */
  TCNT1 = 0;
  TIFR1 = _BV (OCF1A);
  for (uint8_t i = 0; i < n_bits; i++) {
    while (!(TIFR1 & _BV (OCF1A)))
      ;
    TIFR1 = _BV (OCF1A);
    if (bits[i])
      PORTD |= _BV (PD3);
    else
      PORTD &= ~_BV (PD3);
  }
  while (!(TIFR1 & _BV (OCF1A)))
    ;
  PORTD |= _BV (PD3);
  _delay_us (200);                      /* bus idle, more than 11 bits */
}

static void can (uint8_t n) {
  uint8_t d1[4] = { n, (uint8_t) ~n, 0xCA, 0xFE };
  static const uint8_t d2[3] = { 0x02, 0x01, 0x0C };
  can_frame (0x0C1, 0, 0, d1, 4, (n & 15) == 15);
  can_frame (0x18DAF110UL, 1, 0, d2, 3, 0);
  can_frame (0x7DF, 0, 1, 0, 0, 0);
}

int main (void) {
  cli ();
  DDRB |= _BV (PB1) | _BV (PB2);
  DDRB &= ~_BV (PB0);                   /* D8: the jumper to D12, let go */
  DDRD |= _BV (PD3);
  PORTB |= _BV (PB1);
  PORTD |= _BV (PD3);
  OCR1A = 127;                          /* 128 cycles */
  TCCR1A = 0;
  TCCR1B = _BV (WGM12) | _BV (CS10);    /* CTC, clk / 1 */

  for (uint8_t n = 0;; n++) {
    one_wire ();
    ws2812 (n);
    can (n);
    _delay_ms (5);
  }
}
