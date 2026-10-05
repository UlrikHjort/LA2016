/* ***************************************************************************
 *              LogicBridge Examples - Arduino Logic Test Signals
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
 * Known signals on nine pins at once, for trying the analyzer and
 * logicbridge-server's decoders on real hardware: the same signals, on
 * the same analyzer channels, as logicbridge-server --sim makes (see
 * src/kingst-simulator.ads), so what works on one works on the other.
 *
 *   Analyzer  Uno pin   Signal
 *   D0        D9        1 kHz square wave, 50 % (Timer1)
 *   D1        D1 (TX)   UART 115200 8N1: "Hello from Arduino!" CR LF
 *   D2        A5        I2C SCL, about 75 kHz
 *   D3        A4        I2C SDA: a write of 00 AF to 3Ch, then a read
 *                       of 12 34 from 48h (the last byte NACKed)
 *   D4        D13       SPI SCK, about 330 kHz, mode 0
 *   D5        D11       SPI MOSI: 9F 00 00 00
 *   D6        D12       SPI MISO: wire D12 to D8 for FF EF 40 18
 *   D7        D10       SPI CS, active low
 *   D8        D3        10 kHz, 25 % high (Timer2)
 *   GND       GND
 *
 * The square waves run on their own timers; the three buses take turns
 * in the main loop, which repeats about every 3 ms.  The Uno's 115200
 * baud is really 117647 (16 MHz cannot divide to 115200 exactly), 2.1 %
 * fast: well within what a UART, and the decoder, accept.
 *
 * I2C is done in software, bit by bit, and with nothing on the bus the
 * Uno also plays the devices' part: it acknowledges, and sends the bytes
 * read.  SPI is in software too, and MISO needs a device to drive it: the Uno drives D8 with the
 * bits a SPI flash would answer, so a jumper from D8 to D12 stands in
 * for one.
 */

#include <avr/io.h>
#include <stdbool.h>
#include <stdint.h>
#include <util/delay.h>

/*
 * Build options, for trying the decoders' settings (bench.py goes through
 * them): make flash DEFS="-DBAUD=9600 -DPARITY=1"
 *
 *   BAUD         the UART's baud rate (115200); the nearest the Uno can do
 *   DATA_BITS    7 or 8 (8)
 *   PARITY       0 none, 1 even, 2 odd (0)
 *   STOP_BITS    1 or 2 (1)
 *   SPI_MODE     0 .. 3 (0): clock idle low (0, 1) or high (2, 3), data
 *                read on the clock's first edge (0, 2) or second (1, 3)
 *   SPI_LSB_FIRST  1 for the lowest bit first (0)
 *   SPI_FAST     1 for the Uno's SPI hardware at 8 MHz, in place of the
 *                software one (0); MISO then reads as FF, the answer on
 *                D8 cannot keep up
 *   I2C_VARIANT  0 the write and the read; 1 the write's address is not
 *                acknowledged, as with no device there; 2 a write of 00
 *                and a read, to 3Ch, joined by a repeated start
 */
#ifndef BAUD
#define BAUD 115200
#endif
#ifndef DATA_BITS
#define DATA_BITS 8
#endif
#ifndef PARITY
#define PARITY 0
#endif
#ifndef STOP_BITS
#define STOP_BITS 1
#endif
#ifndef SPI_MODE
#define SPI_MODE 0
#endif
#ifndef SPI_LSB_FIRST
#define SPI_LSB_FIRST 0
#endif
#ifndef SPI_FAST
#define SPI_FAST 0
#endif
#ifndef I2C_VARIANT
#define I2C_VARIANT 0
#endif

/* -- UART ---------------------------------------------------------------- */

static void uart_init (void) {
  UCSR0A = _BV (U2X0);
  /* 16 MHz / (8 * (UBRR + 1)), the nearest: 117647 baud for 115200 */
  UBRR0 = (F_CPU + 4UL * BAUD) / (8UL * BAUD) - 1;
  UCSR0B = _BV (TXEN0);
  UCSR0C = _BV (UCSZ01) | (DATA_BITS == 8 ? _BV (UCSZ00) : 0)
           | (PARITY == 1 ? _BV (UPM01) : PARITY == 2 ? _BV (UPM01) | _BV (UPM00) : 0)
           | (STOP_BITS == 2 ? _BV (USBS0) : 0);
}

static void uart_put (char c) {
  while (!(UCSR0A & _BV (UDRE0)))
    ;
  UDR0 = c;
}

static void uart_puts (const char *s) {
  while (*s)
    uart_put (*s++);
  while (!(UCSR0A & _BV (TXC0))) /* the last stop bit is out */
    ;
  UCSR0A |= _BV (TXC0);
}

/* -- SPI ----------------------------------------------------------------- */

#define MISO_OUT PB0 /* D8: the answer a device would give, for D12 */

#define IDLE_HIGH (SPI_MODE >> 1)  /* the clock's idle level */
#define SECOND_EDGE (SPI_MODE & 1) /* data read on the clock's second edge */

/* The clock at its active level (the opposite of idle), or idle */
static inline __attribute__ ((always_inline)) void sck (bool active) {
  if (active != IDLE_HIGH) PORTB |= _BV (PB5); else PORTB &= ~_BV (PB5);
}

static void spi_init (void) {
  DDRB |= _BV (PB2) | _BV (PB3) | _BV (PB5) | _BV (MISO_OUT); /* CS MOSI SCK */
  PORTB |= _BV (PB2) | _BV (MISO_OUT);                          /* idle high */
  sck (false);
#if SPI_FAST
  SPCR = _BV (SPE) | _BV (MSTR) | (IDLE_HIGH ? _BV (CPOL) : 0) | (SECOND_EDGE ? _BV (CPHA) : 0)
         | (SPI_LSB_FIRST ? _BV (DORD) : 0);
  SPSR = _BV (SPI2X); /* 16 MHz / 2 */
#endif
}

#if SPI_FAST

static void spi_transfer (const uint8_t *out, const uint8_t *answer, uint8_t n) {
  (void) answer;
  PORTB &= ~_BV (PB2);
  for (uint8_t k = 0; k < n; k++) {
    SPDR = out[k];
    while (!(SPSR & _BV (SPIF)))
      ;
  }
  PORTB |= _BV (PB2);
}

#else

/* SPI in software, so that the answer on D8 (MISO, through the jumper)
   changes with MOSI, as a device's would: before the clock's first edge
   (modes 0 and 2), or at it (modes 1 and 3) */
static void spi_transfer (const uint8_t *out, const uint8_t *answer, uint8_t n) {
  PORTB &= ~_BV (PB2);
  for (uint8_t k = 0; k < n; k++) {
    for (uint8_t i = 0; i < 8; i++) {
      uint8_t bit = SPI_LSB_FIRST ? 1 << i : 0x80 >> i;
#if SECOND_EDGE
      sck (true);
#endif
      if (out[k] & bit) PORTB |= _BV (PB3); else PORTB &= ~_BV (PB3);
      if (answer[k] & bit) PORTB |= _BV (MISO_OUT); else PORTB &= ~_BV (MISO_OUT);
      _delay_us (0.4);
#if SECOND_EDGE
      sck (false); /* read here */
      _delay_us (0.4);
#else
      sck (true); /* read here */
      _delay_us (0.4);
      sck (false);
#endif
    }
  }
  PORTB &= ~_BV (PB3);
  PORTB |= _BV (MISO_OUT);
  _delay_us (0.5);
  PORTB |= _BV (PB2);
}

#endif

/* -- I2C, in software ---------------------------------------------------- */

#define SDA PC4 /* A4 */
#define SCL PC5 /* A5 */
#define QUARTER 2.5 /* us: a quarter of a 10 us bit */

/* Open drain: low is driven, high is let go and pulled up */
static inline __attribute__ ((always_inline)) void line (uint8_t bit, bool high) {
  if (high) {
    DDRC &= ~_BV (bit);
    PORTC |= _BV (bit);
  } else {
    PORTC &= ~_BV (bit);
    DDRC |= _BV (bit);
  }
}

static void i2c_bit (bool b) {
  line (SDA, b);
  _delay_us (QUARTER);
  line (SCL, true);
  _delay_us (2 * QUARTER);
  line (SCL, false);
  _delay_us (QUARTER);
}

static void i2c_start (void) {
  line (SDA, true);
  line (SCL, true);
  _delay_us (2 * QUARTER);
  line (SDA, false);
  _delay_us (2 * QUARTER);
  line (SCL, false);
  _delay_us (QUARTER);
}

static void i2c_stop (void) {
  line (SDA, false);
  _delay_us (QUARTER);
  line (SCL, true);
  _delay_us (2 * QUARTER);
  line (SDA, true);
  _delay_us (2 * QUARTER);
}

/* A byte and its acknowledge bit (false = ACK), MSB first */
static void i2c_byte (uint8_t v, bool nack) {
  for (int8_t i = 7; i >= 0; i--)
    i2c_bit (v & (1 << i));
  i2c_bit (nack);
}

/* -- Square waves -------------------------------------------------------- */

static void timers_init (void) {
  /* Timer1: toggle OC1A (D9) every 500 us: 1 kHz, 50 % */
  DDRB |= _BV (PB1);
  TCCR1A = _BV (COM1A0);
  TCCR1B = _BV (WGM12) | _BV (CS11); /* CTC, 16 MHz / 8 */
  OCR1A = 999;

  /* Timer2: fast PWM on OC2B (D3), TOP = OCR2A: 10 kHz, 25 % high */
  DDRD |= _BV (PD3);
  TCCR2A = _BV (COM2B1) | _BV (WGM21) | _BV (WGM20);
  TCCR2B = _BV (WGM22) | _BV (CS21); /* 16 MHz / 8 = 2 MHz */
  OCR2A = 199;                       /* 2 MHz / 200 = 10 kHz */
  OCR2B = 49;                        /* 50 of 200 counts high */
}

int main (void) {
  static const uint8_t mosi[] = {0x9F, 0x00, 0x00, 0x00};
  static const uint8_t miso[] = {0xFF, 0xEF, 0x40, 0x18};

  uart_init ();
  spi_init ();
  timers_init ();
  line (SDA, true);
  line (SCL, true);

  for (;;) {
    uart_puts ("Hello from Arduino!\r\n");
    _delay_us (200);

    spi_transfer (mosi, miso, sizeof mosi);
    _delay_us (200);

#if I2C_VARIANT == 0
    i2c_start ();
    i2c_byte (0x3C << 1, false); /* write to 3Ch */
    i2c_byte (0x00, false);
    i2c_byte (0xAF, false);
    i2c_stop ();
    _delay_us (50);
    i2c_start ();
    i2c_byte ((0x48 << 1) | 1, false); /* read from 48h */
    i2c_byte (0x12, false);            /* the "device" sends, we ACK */
    i2c_byte (0x34, true);             /* the last one NACKed */
    i2c_stop ();
#elif I2C_VARIANT == 1
    i2c_start ();
    i2c_byte (0x3C << 1, true); /* nobody there: not acknowledged */
    i2c_stop ();
    _delay_us (50);
    i2c_start ();
    i2c_byte ((0x48 << 1) | 1, false);
    i2c_byte (0x12, false);
    i2c_byte (0x34, true);
    i2c_stop ();
#else
    i2c_start ();
    i2c_byte (0x3C << 1, false); /* write the register number, */
    i2c_byte (0x00, false);
    i2c_start ();                /* and without a stop, read from it */
    i2c_byte ((0x3C << 1) | 1, false);
    i2c_byte (0x12, false);
    i2c_byte (0x34, true);
    i2c_stop ();
#endif
    _delay_us (200);
  }
}
