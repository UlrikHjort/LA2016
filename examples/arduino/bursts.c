/* ***************************************************************************
 *              LogicBridge Examples - Arduino Bursts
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
 * Bursts at irregular times, for gated captures (segments): D13
 * (analyzer D4) goes high, three bytes go out on the UART (D1, analyzer
 * D1, 115200 8N1): A5, the burst's number N (0 .. 255, round and round)
 * and its complement, then D13 goes low again.  After burst N the Uno
 * waits Gap (N) microseconds before the next, between 1 and 12 ms, so
 * that a script that reads N from each segment knows when the next one
 * must come, and can check the time the server gives each segment.
 */

#include <avr/io.h>
#include <stdint.h>
#include <util/delay.h>

#define BAUD 115200UL

/* The wait after burst n, us: 1000 + 500 x ((37 n) mod 23) */
static uint16_t gap_us (uint8_t n) {
  return 1000 + 500 * (uint16_t) ((37u * n) % 23u);
}

static void put (uint8_t byte) {
  while (!(UCSR0A & _BV (UDRE0)))
    ;
  UDR0 = byte;
}

static void wait_us (uint16_t us) {
  /* 500 us at a time: _delay_us wants a constant */
  for (uint16_t k = 0; k < us / 500; k++)
    _delay_us (500);
}

int main (void) {
  /* As logic_demo: 16 MHz / (8 * (UBRR + 1)), 117647 baud for 115200 */
  UCSR0A = _BV (U2X0);
  UBRR0 = (F_CPU + 4UL * BAUD) / (8UL * BAUD) - 1;
  UCSR0B = _BV (TXEN0);
  UCSR0C = _BV (UCSZ01) | _BV (UCSZ00);
  DDRB |= _BV (PB5);                          /* D13 */

  for (uint8_t n = 0;; n++) {
    PORTB |= _BV (PB5);
    put (0xA5);
    put (n);
    put ((uint8_t) ~n);
    while (!(UCSR0A & _BV (TXC0)))            /* the last stop bit out */
      ;
    UCSR0A |= _BV (TXC0);
    PORTB &= ~_BV (PB5);
    wait_us (gap_us (n));
  }
}
