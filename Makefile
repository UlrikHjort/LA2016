# =============================================================================
# Kingst logic analyzer tools - Makefile
# =============================================================================
#
#   make                 build everything into bin/: la-cli,
#                        logicbridge-server and logicbridge-gui; what
#                        cannot be built for want of libusb, GNATCOLL or
#                        GtkAda is left out, and said so
#   make deps-check      what the build needs, what of it is missing here,
#                        and how to install it; and what the tests and the
#                        Arduino examples use besides
#   make deps            the same, then installs what the build is missing
#                        with apt (Debian, Ubuntu), after asking
#   make check           decoder tests and the server's protocol tests,
#                        on its simulated analyzer (no analyzer needed)
#   make check-web       the browser client in headless Firefox (needs
#                        Firefox), on the simulated analyzer
#   make check-gui       the GtkAda GUI on an invisible display (needs Xvfb
#                        and xdotool: see tests/gui_driver.py)
#   make check-hw        loopback test on the analyzer: wire PWM1 to CH0
#   make firmware        extract the MCU firmware and FPGA bitstreams from
#                        KingstVIS into firmware/ (KINGSTVIS=path/KingstVIS)
#   make install         bin/ (the programs built), the web interface, the
#                        documentation and a systemd user unit, under
#                        PREFIX (default /usr/local); build first, as
#                        yourself, then install (with sudo for a system
#                        prefix).  DESTDIR is honoured for packaging.
#   make install-firmware   firmware/ too, to PREFIX/share/logicbridge
#   make install-udev    as root: a udev rule for the analyzer on USB
#                        without root (group UDEV_GROUP, default plugdev)
#   make uninstall       (and uninstall-udev)
#   make package         what is built, as a tarball to install on another
#                        computer of the same kind (sudo ./install.sh)
#   make clean
#
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.

GPRBUILD := gprbuild -q -p
KINGSTVIS ?= $(HOME)/prg/KingstVIS/KingstVIS
SIGROK_UTIL_URL := https://github.com/sigrokproject/sigrok-util.git

BIN_DIR  := bin

#  Each part first checks that what it needs is here, for a clear message
#  instead of gprbuild's; make (all) checks everything once, up front
NEED := $(if $(DEPS_CHECKED),:,sh contrib/check-deps.sh --need)

PREFIX           ?= /usr/local
BINDIR           := $(PREFIX)/bin
DATADIR          := $(PREFIX)/share/logicbridge
DOCDIR           := $(PREFIX)/share/doc/logicbridge
#  Where systemd looks for user units: fine for /usr/local and /usr; for a
#  PREFIX in your home, use SYSTEMD_USER_DIR=~/.config/systemd/user
SYSTEMD_USER_DIR ?= $(PREFIX)/lib/systemd/user
#  The udev rule: /etc, as rules there are the machine's own
UDEV_DIR         ?= /etc/udev/rules.d
UDEV_GROUP       ?= plugdev

#  make package: named for the version and the Debian architecture
VERSION ?= $(shell git describe --always --dirty 2> /dev/null || \
             sed -n 's/.*Version : constant String := "\(.*\)";/\1/p' server/src/server.ads)
ARCH    ?= $(shell dpkg --print-architecture 2> /dev/null || uname -m)
PACKAGE := logicbridge-$(VERSION)-$(ARCH)
DIST    := dist

PROGRAMS := logicbridge-server logicbridge-gui la-cli

.PHONY: all cli server gui deps-check deps check check-web check-gui check-hw \
        firmware clean install install-firmware install-udev uninstall \
        uninstall-udev package

#  cli server gui, as far as what they need is here
all:
	@targets=$$(sh contrib/check-deps.sh --targets) && \
	$(MAKE) --no-print-directory DEPS_CHECKED=1 $$targets && \
	sh contrib/check-deps.sh --skipped "$$targets"

deps-check:
	@sh contrib/check-deps.sh

deps:
	@sh contrib/check-deps.sh --install

#  la-cli.  Needs libusb-1.0
cli:
	@$(NEED) gnat libusb
	$(GPRBUILD) -P la_cli.gpr

#  logicbridge-server (docs/PROTOCOL.md).  Needs libusb-1.0 and GNATCOLL
server:
	@$(NEED) gnat libusb gnatcoll
	$(GPRBUILD) -P server/logicbridge_server.gpr

#  The GtkAda front end for the server.  Needs GtkAda and GNATCOLL
gui:
	@$(NEED) gnat gnatcoll gtkada
	$(GPRBUILD) -P gui/logicbridge_gui.gpr

check: all
	$(GPRBUILD) -P tests/tests.gpr
	obj/tests/test_decoders
	python3 -W ignore tests/test_server.py

check-web: all
	python3 -W ignore tests/test_web.py

check-gui: all
	python3 -W ignore tests/test_gui.py

#  The analyzer's PWM1 output drives CH0; each capture must see exactly
#  the frequency set, with every period the same length
check-hw: all
	@set -e; for rate in 10M 100M 200M; do \
	  out=$$(bin/la-cli capture -r $$rate -n 2M -c 0 --pwm 1M); \
	  line=$$(echo "$$out" | grep '^D0'); echo "$$rate: $$line"; \
	  echo "$$line" | grep -q '1.000 MHz *1.000 us .. 1.000 us' \
	    || { echo "FAIL at $$rate"; exit 1; }; \
	done; \
	out=$$(bin/la-cli capture -r 100M -n 1M -c 0 --pwm 1k --trigger 0r --pre 30); \
	echo "$$out" | grep -q 'trigger at sample' || { echo "FAIL: no trigger"; exit 1; }; \
	echo "check-hw: passed"

#  Uses the sigrok project's extraction script (GPL, fetched, not kept)
firmware:
	@test -x "$(KINGSTVIS)" || { echo "KingstVIS not found: $(KINGSTVIS)"; exit 1; }
	rm -rf obj/sigrok-util
	git clone -q --depth 1 $(SIGROK_UTIL_URL) obj/sigrok-util
	mkdir -p firmware
	cd firmware && python3 ../obj/sigrok-util/firmware/kingst-la/sigrok-fwextract-kingst-la2016 "$(KINGSTVIS)"

#  Paths in the unit are those of the installed files
SUBST := sed -e 's|@BINDIR@|$(BINDIR)|g' -e 's|@DOCDIR@|$(DOCDIR)|g'

install:
	@[ -x $(BIN_DIR)/logicbridge-server ] || \
	  { echo "build first: make, or on a computer without GtkAda make cli server"; exit 1; }
	install -d $(DESTDIR)$(BINDIR) $(DESTDIR)$(DATADIR)/web \
	  $(DESTDIR)$(DOCDIR)/images $(DESTDIR)$(DOCDIR)/arduino/setups \
	  $(DESTDIR)$(SYSTEMD_USER_DIR)
	#  The programs built: a computer that only serves the analyzer has no GUI
	for p in $(PROGRAMS); do [ ! -x $(BIN_DIR)/$$p ] || \
	  install -m 755 $(BIN_DIR)/$$p $(DESTDIR)$(BINDIR); done
	install -m 755 logicbridge.sh $(DESTDIR)$(BINDIR)/logicbridge
	install -m 644 web/*.html web/*.js web/*.css $(DESTDIR)$(DATADIR)/web
	install -m 644 README.md LICENSE docs/PROTOCOL.md docs/MANUAL.md $(DESTDIR)$(DOCDIR)
	install -m 644 docs/images/*.png docs/images/*.svg $(DESTDIR)$(DOCDIR)/images
	install -m 644 examples/arduino/README.md examples/arduino/*.c \
	  examples/arduino/Makefile examples/arduino/*.py $(DESTDIR)$(DOCDIR)/arduino
	install -m 644 examples/arduino/setups/*.json $(DESTDIR)$(DOCDIR)/arduino/setups
	$(SUBST) contrib/logicbridge-server.service.in \
	  > $(DESTDIR)$(SYSTEMD_USER_DIR)/logicbridge-server.service
	chmod 644 $(DESTDIR)$(SYSTEMD_USER_DIR)/logicbridge-server.service
	@echo "Installed under $(DESTDIR)$(PREFIX).  Start with: logicbridge [--sim]"
	@echo "For the analyzer on USB without root, once: sudo make install-udev"
	@echo "Its firmware (make firmware): make install-firmware, or keep using firmware/ here"

#  Kingst's firmware, extracted here: for this computer only, never for
#  a package
install-firmware:
	@ls firmware/kingst-*.fw > /dev/null 2>&1 || { echo "no firmware yet: make firmware"; exit 1; }
	install -d $(DESTDIR)$(DATADIR)/firmware
	install -m 644 firmware/kingst-*.fw firmware/kingst-*.bitstream $(DESTDIR)$(DATADIR)/firmware

#  The group is made if the system has none (Fedora, Arch); the user who
#  ran sudo is told if they still have to join it
install-udev:
	install -d $(DESTDIR)$(UDEV_DIR)
	sed -e 's|@UDEV_GROUP@|$(UDEV_GROUP)|g' contrib/70-kingst.rules.in \
	  > $(DESTDIR)$(UDEV_DIR)/70-kingst.rules
	chmod 644 $(DESTDIR)$(UDEV_DIR)/70-kingst.rules
	@if [ -z "$(DESTDIR)" ]; then \
	  getent group $(UDEV_GROUP) > /dev/null || groupadd --system $(UDEV_GROUP); \
	  udevadm control --reload && udevadm trigger --subsystem-match=usb; \
	  user=$${SUDO_USER:-$$(id -un)}; \
	  if id -nG "$$user" | grep -qw $(UDEV_GROUP); then \
	    echo "Rule installed; $$user is in $(UDEV_GROUP)."; \
	  else \
	    echo "Rule installed.  Now: sudo usermod -aG $(UDEV_GROUP) $$user, and log in again"; \
	  fi; \
	fi

uninstall-udev:
	rm -f $(DESTDIR)$(UDEV_DIR)/70-kingst.rules
	@[ -n "$(DESTDIR)" ] || udevadm control --reload

uninstall:
	rm -f $(addprefix $(DESTDIR)$(BINDIR)/,$(PROGRAMS) logicbridge)
	rm -rf $(DESTDIR)$(DATADIR) $(DESTDIR)$(DOCDIR)
	rm -f $(DESTDIR)$(SYSTEMD_USER_DIR)/logicbridge-server.service

#  install and install-udev into a staging tree, with install.sh,
#  uninstall.sh and the lists of what they install; owned by root in the
#  tarball, and not writable by group or others.  Never the firmware.
package:
	@[ -x $(BIN_DIR)/logicbridge-server ] || { echo "build first: make, or make cli server"; exit 1; }
	rm -rf $(DIST)/$(PACKAGE) $(DIST)/$(PACKAGE).tar.gz
	umask 022 && $(MAKE) --no-print-directory install DESTDIR=$(abspath $(DIST))/$(PACKAGE)/root > /dev/null
	umask 022 && $(MAKE) --no-print-directory install-udev DESTDIR=$(abspath $(DIST))/$(PACKAGE)/root > /dev/null
	sed -e 's|@PREFIX@|$(PREFIX)|g' -e 's|@ARCH@|$(ARCH)|g' -e 's|@UDEV_GROUP@|$(UDEV_GROUP)|g' \
	  contrib/package-install.sh.in > $(DIST)/$(PACKAGE)/install.sh
	install -m 644 /dev/null $(DIST)/$(PACKAGE)/files
	cd $(DIST)/$(PACKAGE)/root && find . ! -type d | sed 's|^\.||' | sort > ../files
	cd $(DIST)/$(PACKAGE)/root && find . -mindepth 1 -depth -type d -path '*logicbridge*' | sed 's|^\.||' > ../dirs
	install -m 755 contrib/package-uninstall.sh $(DIST)/$(PACKAGE)/uninstall.sh
	chmod 755 $(DIST)/$(PACKAGE)/install.sh
	tar -czf $(DIST)/$(PACKAGE).tar.gz --owner=0 --group=0 --mode=go-w -C $(DIST) $(PACKAGE)
	@echo "$(DIST)/$(PACKAGE).tar.gz: copy it over, then tar -xzf it and sudo ./install.sh"

clean:
	rm -rf obj bin
	$(MAKE) -C examples/arduino clean
