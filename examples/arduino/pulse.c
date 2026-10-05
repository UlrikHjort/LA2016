/* ***************************************************************************
 *              LogicBridge Examples - Arduino Rare Pulse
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
 * A rare, short pulse, for trying the trigger and long captures of a
 * quiet signal: D9 (analyzer D0) is low, and once a second goes high for
 * one clock cycle, 62.5 ns (the two writes below compile to two "out"
 * instructions, a cycle each).  D10 (analyzer D7) is high all the time, and
 * D3 (analyzer D8) low, as levels for a trigger to ask for.
 */

#include <avr/interrupt.h>
#include <avr/io.h>
#include <util/delay.h>

int main (void) {
  cli ();
  DDRB |= _BV (PB1) | _BV (PB2);
  DDRD |= _BV (PD3);
  PORTB = _BV (PB2);
  PORTD &= ~_BV (PD3);
  for (;;) {
    _delay_ms (1000);
    PINB = _BV (PB1); /* high */
    PINB = _BV (PB1); /* and low again, a cycle later */
  }
}
