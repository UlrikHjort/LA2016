/* ***************************************************************************
 *              LogicBridge Examples - Arduino Gray-Code Counter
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
 * A 9-bit Gray-code counter on the nine pins of logic_demo.c's wiring,
 * bit N on the pin that goes to analyzer channel N, for checking that a
 * capture has every sample, once, in order (check_gray.py).
 *
 *   Analyzer  Uno pin      Analyzer  Uno pin
 *   D0        D9           D5        D11
 *   D1        D1           D6        D8 (through the jumper to D12)
 *   D2        A5           D7        D10
 *   D3        A4           D8        D3
 *   D4        D13
 *
 * In a Gray code one bit changes at a time, which suits pins on three
 * different ports, that cannot change together: every change a capture
 * shows must be the next step of the sequence, a single bit.  And with
 * interrupts off the program is an exact number of clock cycles a step,
 * the same every time round its 512 steps, so each step lasts the same
 * number of samples (within one) every time: a sample lost or doubled
 * anywhere shows.
 *
 * STEP_US is the delay in a step, in microseconds: 5 by default (a step
 * takes about 6.5 us); build with DEFS="-DSTEP_US=0" for the fastest,
 * about 1 us a step, as a denser signal.
 */

#include <avr/interrupt.h>
#include <avr/io.h>
#include <stdint.h>
#include <util/delay.h>

#ifndef STEP_US
#define STEP_US 5
#endif

/* Writing a 1 to a PIN register toggles the pin: one instruction */
static volatile uint8_t *const toggle[9] = {&PINB, &PIND, &PINC, &PINC, &PINB,
                                            &PINB, &PINB, &PINB, &PIND};
static const uint8_t mask[9] = {_BV (PB1), _BV (PD1), _BV (PC5), _BV (PC4), _BV (PB5),
                                _BV (PB3), _BV (PB0), _BV (PB2), _BV (PD3)};

/* The bit that changes at each of the 512 steps */
static uint8_t step_bit[512];

int main (void) {
  cli ();
  /* Step n of a Gray code changes the bit that is the lowest 1 of n;
     the last step changes the top bit, back to zero */
  for (uint16_t n = 1; n <= 512; n++) {
    uint8_t b = 0;
    while (b < 8 && !(n & (1u << b)))
      b++;
    step_bit[n - 1] = b;
  }

  DDRB |= _BV (PB0) | _BV (PB1) | _BV (PB2) | _BV (PB3) | _BV (PB5);
  DDRC |= _BV (PC4) | _BV (PC5);
  DDRD |= _BV (PD1) | _BV (PD3);
  PORTB &= ~(_BV (PB0) | _BV (PB1) | _BV (PB2) | _BV (PB3) | _BV (PB5));
  PORTC &= ~(_BV (PC4) | _BV (PC5));
  PORTD &= ~(_BV (PD1) | _BV (PD3));

  for (;;) {
    for (uint16_t i = 0; i < 512; i++) {
      uint8_t b = step_bit[i];
      *toggle[b] = mask[b];
#if STEP_US > 0
      _delay_us (STEP_US);
#endif
    }
  }
}
