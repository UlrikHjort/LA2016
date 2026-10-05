# Test signals for the analyzer and LogicBridge's decoders, on an Arduino
# Uno (ATmega328P, 16 MHz), in plain C with avr-gcc.  See README.md.
#
#   make                 build logic_demo, gray_counter, pulse, pwm_demo, bursts,
#                        protocols
#   make flash           build and upload logic_demo (PORT=/dev/ttyACM0)
#   make flash-gray_counter   (also flash-pulse, flash-pwm_demo, flash-bursts, ...)
#   make flash DEFS="-DBAUD=9600"    with build options (see the sources)
#
# Needs avr-gcc, avr-libc and avrdude (apt install gcc-avr avr-libc avrdude).
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.

MCU      := atmega328p
F_CPU    := 16000000UL
PORT     ?= /dev/ttyACM0
DEFS     ?=

CC       := avr-gcc
CFLAGS   := -mmcu=$(MCU) -DF_CPU=$(F_CPU) -Os -std=gnu99 -Wall -Wextra $(DEFS)

PROGRAMS := logic_demo gray_counter pulse pwm_demo bursts protocols

.PHONY: all flash clean $(addprefix flash-,$(PROGRAMS))

all: $(PROGRAMS:%=%.hex)

#  Options change the program, so rebuild when they do
.defs: FORCE
	@echo '$(DEFS)' | cmp -s - $@ || echo '$(DEFS)' > $@
FORCE:

%.elf: %.c .defs
	$(CC) $(CFLAGS) -o $@ $<
	avr-size $@

%.hex: %.elf
	avr-objcopy -O ihex -R .eeprom $< $@

flash: flash-logic_demo

$(addprefix flash-,$(PROGRAMS)): flash-%: %.hex
	avrdude -q -q -p m328p -c arduino -P $(PORT) -b 115200 -U flash:w:$<:i

clean:
	rm -f *.elf *.hex .defs
