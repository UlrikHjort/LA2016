#!/bin/sh
#  What LogicBridge needs to build, what of it is missing on this computer,
#  and how to get it; and what the tests and the Arduino examples use
#  besides.  Used by the Makefile:
#
#    check-deps.sh                  the report               (make deps-check)
#    check-deps.sh --install        the report, then offers to install what
#                                   is missing, with apt     (make deps)
#    check-deps.sh --targets        the make targets that can be built, on
#                                   stdout; the report on stderr if
#                                   something is missing     (make)
#    check-deps.sh --skipped TARGETS  after make: what was not built
#    check-deps.sh --need gnat|libusb|gnatcoll|gtkada ...
#                                   fails with the report if one of them is
#                                   missing                  (make server ...)
#
#  GNATCOLL and GtkAda are looked for the way the build finds them: by
#  gprbuild, through the project files gnatcoll.gpr and gtkada.gpr.
#  libusb-1.0 is the shared library itself (libusb-1.0.so.0): the programs
#  link to it by that name, so its -dev package is not needed.
#
#  Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.

mode=${1:-report}

have() { command -v "$1" > /dev/null 2>&1; }

#  Can gprbuild find the project file NAME.gpr?
find_gpr() {
  dir=$(mktemp -d) || return 1
  printf 'with "%s";\nproject Probe is\n   for Source_Dirs use ();\nend Probe;\n' "$1" \
    > "$dir/probe.gpr"
  gprbuild -q -P "$dir/probe.gpr" > /dev/null 2>&1
  status=$?
  rm -rf "$dir"
  return $status
}

#  libusb-1.0.so.0, where the dynamic linker finds it
find_libusb() {
  if have ldconfig; then
    ldconfig -p 2> /dev/null | grep -q 'libusb-1\.0\.so\.0 '
  else
    /sbin/ldconfig -p 2> /dev/null | grep -q 'libusb-1\.0\.so\.0 '
  fi
}

#  The Debian or Ubuntu package with what is missing; the GNATCOLL and
#  GtkAda names carry version numbers that change between releases
apt_package() {
  have apt-cache || return 0
  case $1 in
    gnatcoll) apt-cache pkgnames libgnatcoll | grep -E '^libgnatcoll(-core)?[0-9]*-dev$' | sort | tail -1 ;;
    gtkada)   apt-cache pkgnames libgtkada | grep -E '^libgtkada[0-9.]*-dev$' | sort | tail -1 ;;
    libusb)   echo libusb-1.0-0 ;;
  esac
}

installed() {
  [ "$(dpkg-query -W -f='${Status}' "$1" 2> /dev/null)" = "install ok installed" ]
}

#  After make: no probing needed
if [ "$mode" = --skipped ]; then
  skipped=
  for t in cli server gui; do
    case " $2 " in
      *" $t "*) ;;
      *) case $t in
           cli) skipped="$skipped la-cli" ;;
           *)   skipped="$skipped logicbridge-$t" ;;
         esac ;;
    esac
  done
  [ -z "$skipped" ] ||
    echo "Not built:$skipped; make deps-check tells why"
  exit 0
fi

#  --- What is here --------------------------------------------------------

gnat_ok=no gnatcoll_ok=no gtkada_ok=no libusb_ok=no
find_libusb && libusb_ok=yes
probe() {
  for lib in "$@"; do
    find_gpr $lib && eval "${lib}_ok=yes"
  done
}
ok() { eval "[ \"\$${1}_ok\" = yes ]"; }

if have gnat && have gprbuild; then
  gnat_ok=yes
  if [ "$mode" = --need ]; then
    #  Only what was asked for, unless it is missing
    shift
    for lib in "$@"; do
      case $lib in gnat|libusb) ;; *) probe $lib ;; esac
    done
    for lib in "$@"; do
      ok $lib || break
    done
    ok $lib && exit 0
    ok gnatcoll || probe gnatcoll
    ok gtkada || probe gtkada
  else
    probe gnatcoll gtkada
  fi
fi

#  --- What is missing, and the packages that have it ----------------------

packages= notes=
if [ $gnat_ok = no ]; then
  have gnat || packages="$packages gnat"
  have gprbuild || packages="$packages gprbuild"
fi
[ $libusb_ok = yes ] || packages="$packages $(apt_package libusb)"
for lib in gnatcoll gtkada; do
  ok $lib && continue
  pkg=$(apt_package $lib)
  if [ -z "$pkg" ]; then
    have apt-cache &&
      notes="$notes
  No package for $lib.gpr in this system's package sources."
  elif installed "$pkg"; then
    #  Installed, so a gprbuild that is not the system's own (from AdaCore
    #  or Alire) is not looking there
    if [ $gnat_ok = yes ]; then
      gpr=$(dpkg -L "$pkg" | grep "/$lib\.gpr\$" | head -1)
      notes="$notes
  $pkg is installed, but $(command -v gprbuild) does not look where it
  put $lib.gpr; tell it: export GPR_PROJECT_PATH=$(dirname "${gpr:-/usr/share/gpr/x}")"
    fi
  else
    packages="$packages $pkg"
  fi
done
#  apt only where there is apt
have apt-cache || packages=

#  --- What the tests and examples use, besides the build -------------------

#  Xvfb and xdotool may also sit unpacked in the tests' own folder (see
#  tests/gui_driver.py)
LOCAL="$HOME/.cache/logicbridge-test/root/usr/bin"
have_tool() { have "$1" || [ -x "$LOCAL/$1" ]; }

extras= extra_packages=
extra() {   # what it is for, found?, apt packages
  if [ "$2" = yes ]; then
    extras="$extras
  found    $1"
  else
    extras="$extras
  MISSING  $1"
    extra_packages="$extra_packages $3"
  fi
}
yes_if() { "$@" > /dev/null 2>&1 && echo yes || echo no; }

extra "Python 3: make check, and the scripts"        "$(yes_if have python3)" python3
extra "numpy: the Arduino check scripts"             "$(yes_if python3 -c 'import numpy')" python3-numpy
extra "Firefox: make check-web"                      "$(yes_if have firefox)" firefox
extra "Xvfb and xdotool: make check-gui"             "$( (have_tool Xvfb && have_tool xdotool) && echo yes || echo no)" "xvfb xdotool"
extra "ImageMagick (import): screenshots of the tests" "$(yes_if have import)" imagemagick
extra "git: make firmware"                           "$(yes_if have git)" git
extra "avr-gcc, avr-libc, avrdude: the Arduino examples" \
  "$( (have avr-gcc && have avrdude && [ -d /usr/lib/avr/include ]) && echo yes || echo no)" \
  "gcc-avr avr-libc avrdude"
have apt-cache || extra_packages=

#  --- The report -----------------------------------------------------------

state() { [ "$1" = yes ] && echo "found  " || echo "MISSING"; }

report() {
  if [ $gnat_ok = yes ]; then
    version=$(gnat --version 2> /dev/null | head -1)
    echo "  GNAT and gprbuild   found    ($version)"
  else
    echo "  GNAT and gprbuild   MISSING  (everything)"
  fi
  echo "  libusb-1.0          $(state $libusb_ok)  (la-cli, logicbridge-server)"
  if [ $gnat_ok = yes ]; then
    echo "  GNATCOLL            $(state $gnatcoll_ok)  (logicbridge-server, logicbridge-gui)"
    echo "  GtkAda              $(state $gtkada_ok)  (logicbridge-gui)"
  else
    echo "  GNATCOLL, GtkAda    looked for once gprbuild is here"
  fi
  [ -z "$notes" ] || echo "$notes"
  if [ -n "$packages" ]; then
    . /etc/os-release 2> /dev/null
    echo
    echo "To install what is missing${PRETTY_NAME:+ ($PRETTY_NAME)}:"
    echo "  sudo apt install$packages"
    [ "$mode" = --install ] || echo "or: make deps, which asks before it runs that."
  elif ! have apt-cache && [ "$gnat_ok$libusb_ok$gnatcoll_ok$gtkada_ok" != yesyesyesyes ]; then
    echo
    echo "Install what is missing from your distribution's packages (the names"
    echo "vary; tested on Debian and Ubuntu only), or build it from source.  If"
    echo "a .gpr file is somewhere gprbuild does not look, add its folder to"
    echo "GPR_PROJECT_PATH."
  fi
}

report_extras() {
  echo
  echo "For the tests and the Arduino examples (not needed to build):$extras"
  if [ -n "$extra_packages" ]; then
    echo "  sudo apt install$extra_packages"
  fi
}

case $mode in
  report)
    echo "What LogicBridge needs to build:"
    report
    report_extras ;;

  --install)
    echo "What LogicBridge needs to build:"
    report
    report_extras
    if [ -z "$packages" ]; then
      have apt-cache && printf '\nNothing the build needs to install with apt.\n'
      exit 0
    fi
    echo
    printf "Run sudo apt install%s now? [y/N] " "$packages"
    read -r answer
    case $answer in
      [yY]*) sudo apt install$packages ;;
      *)     echo "Not installed." ;;
    esac ;;

  --targets)
    if [ $gnat_ok = no ]; then
      { echo "Cannot build: GNAT and gprbuild are needed."; report; } >&2
      exit 1
    fi
    targets=
    [ $libusb_ok = yes ] && targets="cli"
    [ $libusb_ok = yes ] && [ $gnatcoll_ok = yes ] && targets="$targets server"
    [ $gtkada_ok = yes ] && [ $gnatcoll_ok = yes ] && targets="$targets gui"
    if [ "$libusb_ok$gnatcoll_ok$gtkada_ok" != yesyesyes ]; then
      { echo "Not everything can be built here:"; report;
        echo; echo "Building what can be built."; echo; } >&2
    fi
    if [ -z "$targets" ]; then
      echo "Nothing can be built here." >&2
      exit 1
    fi
    echo "$targets" ;;

  --need)
    { echo "Cannot build this: something it needs is missing."; report; } >&2
    exit 1 ;;

  *)
    echo "usage: $0 [--install | --targets | --skipped TARGETS | --need gnat|libusb|gnatcoll|gtkada ...]" >&2
    exit 2 ;;
esac
