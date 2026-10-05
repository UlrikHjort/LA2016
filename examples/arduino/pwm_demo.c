/* ***************************************************************************
 *              LogicBridge Examples - Arduino PWM Demo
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
 * PWM, made by the Uno's timers, for the analyzer to measure:
 *
 * D9, D10 (analyzer D0, D7): a half bridge's two gate signals, as a motor
 *   or a switching supply drives them: 20 kHz, the high side (D9) and the
 *   low side (D10) never on together, with a dead time of 500 ns between
 *   one turning off and the other on.  The high side's duty cycle ramps
 *   10 % .. 90 % and back over 6.4 s, a motor speeding up and slowing
 *   down.  Timer 1 in phase-correct mode, D10 inverted and switching 8
 *   counts later: 8 x 62.5 ns.
 *
 * D11, D3 (analyzer D5, D8): a PWM "DAC": 62.5 kHz PWM whose duty cycle
 *   follows a sine (D11) and a cosine (D3), 256 steps a period, a new
 *   step every PWM period: 244 Hz.  Behind an RC low-pass filter this is
 *   an analog sine; the analyzer reads it back from the pulse widths.
 *   Timer 2 in fast PWM mode; high for (value + 1) clock cycles.
 *
 * D13 (analyzer D4): high during the sine's first half, to trigger on.
 *
 * Built with -DSERVO, D9 and D10 are instead two hobby servos' signals:
 * 50 Hz, a pulse of 1.0 .. 2.0 ms giving the servo's position.  D9
 * sweeps 1.0 .. 2.0 ms and back in 10 us steps, a step each frame; D10
 * stays at 1.5 ms, the middle.  Timer 1 in fast PWM mode, 0.5 us a count.
 */

#include <avr/interrupt.h>
#include <avr/io.h>
#include <avr/pgmspace.h>
#include <stdint.h>

/* round (128 + 120 * sin (2 pi i / 256)), i = 0 .. 255 */
static const uint8_t sine[256] PROGMEM = {
  128, 131, 134, 137, 140, 143, 146, 149, 151, 154, 157, 160, 163, 166, 168, 171,
  174, 177, 179, 182, 185, 187, 190, 192, 195, 197, 199, 202, 204, 206, 209, 211,
  213, 215, 217, 219, 221, 223, 224, 226, 228, 229, 231, 232, 234, 235, 236, 238,
  239, 240, 241, 242, 243, 244, 244, 245, 246, 246, 247, 247, 247, 248, 248, 248,
  248, 248, 248, 248, 247, 247, 247, 246, 246, 245, 244, 244, 243, 242, 241, 240,
  239, 238, 236, 235, 234, 232, 231, 229, 228, 226, 224, 223, 221, 219, 217, 215,
  213, 211, 209, 206, 204, 202, 199, 197, 195, 192, 190, 187, 185, 182, 179, 177,
  174, 171, 168, 166, 163, 160, 157, 154, 151, 149, 146, 143, 140, 137, 134, 131,
  128, 125, 122, 119, 116, 113, 110, 107, 105, 102,  99,  96,  93,  90,  88,  85,
   82,  79,  77,  74,  71,  69,  66,  64,  61,  59,  57,  54,  52,  50,  47,  45,
   43,  41,  39,  37,  35,  33,  32,  30,  28,  27,  25,  24,  22,  21,  20,  18,
   17,  16,  15,  14,  13,  12,  12,  11,  10,  10,   9,   9,   9,   8,   8,   8,
    8,   8,   8,   8,   9,   9,   9,  10,  10,  11,  12,  12,  13,  14,  15,  16,
   17,  18,  20,  21,  22,  24,  25,  27,  28,  30,  32,  33,  35,  37,  39,  41,
   43,  45,  47,  50,  52,  54,  57,  59,  61,  64,  66,  69,  71,  74,  77,  79,
   82,  85,  88,  90,  93,  96,  99, 102, 105, 107, 110, 113, 116, 119, 122, 125,
};

/* The sine's next step, at the start of each PWM period; the compare
   registers take the new value at the start of the period after */
ISR (TIMER2_OVF_vect) {
  static uint8_t i;
  OCR2A = pgm_read_byte (&sine[i]);
  OCR2B = pgm_read_byte (&sine[(uint8_t) (i + 64)]);
  if (i == 0)
    PORTB |= _BV (PB5);
  else if (i == 128)
    PORTB &= ~_BV (PB5);
  i++;
}

#ifdef SERVO

#define US(t) (2 * (t) - 1) /* compare value for a pulse of t us */

static void timer1_start (void) {
  ICR1 = 39999;             /* 20 ms */
  OCR1A = US (1000);
  OCR1B = US (1500);
  TCCR1A = _BV (COM1A1) | _BV (COM1B1) | _BV (WGM11);
  TCCR1B = _BV (WGM13) | _BV (WGM12) | _BV (CS11); /* mode 14, clk / 8 */
}

/* Once a frame: the next position */
static void timer1_frame (void) {
  static uint16_t pulse = 1000;
  static int8_t step = 10;
  if (pulse + step > 2000 || pulse + step < 1000)
    step = -step;
  pulse += step;
  OCR1A = US (pulse);
}

#define FRAMES_PER_STEP 1

#else

#define TOP 400             /* 2 x 400 cycles: 20 kHz */
#define DEAD 8              /* 8 x 62.5 ns = 500 ns */

static void timer1_start (void) {
  ICR1 = TOP;
  OCR1A = TOP / 10;
  OCR1B = TOP / 10 + DEAD;
  /* D9 high while the count is below OCR1A, D10 while it is above OCR1B */
  TCCR1A = _BV (COM1A1) | _BV (COM1B1) | _BV (COM1B0) | _BV (WGM11);
  TCCR1B = _BV (WGM13) | _BV (CS10); /* mode 10, phase correct, clk / 1 */
}

/* Every 10 ms: the duty cycle a step (0.25 %) further, 10 % .. 90 % */
static void timer1_frame (void) {
  static uint16_t on = TOP / 10;
  static int8_t step = 1;
  if (on + step > TOP * 9 / 10 || on + step < TOP / 10)
    step = -step;
  on += step;
  OCR1A = on;
  OCR1B = on + DEAD;
}

#define FRAMES_PER_STEP 200

#endif

int main (void) {
  DDRB |= _BV (PB1) | _BV (PB2) | _BV (PB3) | _BV (PB5); /* D9 D10 D11 D13 */
  DDRD |= _BV (PD3);                                     /* D3 */

  timer1_start ();

  OCR2A = OCR2B = 128;
  TCCR2A = _BV (COM2A1) | _BV (COM2B1) | _BV (WGM21) | _BV (WGM20); /* fast PWM */
  TCCR2B = _BV (CS20);                                              /* clk / 1 */
  TIMSK2 = _BV (TOIE2);
  sei ();

  /* Timer 1's overflow flag marks each of its periods; the compare
     registers are buffered, so changing them anywhere in a period is safe */
  for (uint16_t frames = 0;;) {
    while (!(TIFR1 & _BV (TOV1)))
      ;
    TIFR1 = _BV (TOV1);
    if (++frames == FRAMES_PER_STEP) {
      frames = 0;
      timer1_frame ();
    }
  }
}
