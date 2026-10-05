# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.
"""Drives logicbridge-gui on an invisible display, for tests and
screenshots: an Xvfb server of its own, with xdotool for the mouse and
keyboard, so nothing touches the display of whoever runs it.

Xvfb and xdotool are looked for on the PATH, and else in
~/.cache/logicbridge-test/root, where they can be put without root:

    mkdir -p ~/.cache/logicbridge-test/debs && cd ~/.cache/logicbridge-test/debs
    apt-get download xvfb xdotool libxdo3
    for d in *.deb; do dpkg-deb -x $d ../root; done
"""

import os
import shutil
import socket
import subprocess
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOCAL = os.path.expanduser("~/.cache/logicbridge-test/root")


def tool(name):
    path = shutil.which(name) or os.path.join(LOCAL, "usr/bin", name)
    if not os.path.exists(path):
        raise RuntimeError("%s is needed (see tests/gui_driver.py)" % name)
    return path


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Gui:
    """The server and the GUI on an invisible display"""

    def __init__(self, server_args=("--sim",), gui_args=(), width=1500, height=900,
                 display=None, home=None):
        self.display = display or ":%d" % (90 + os.getpid() % 100)
        self.env = dict(os.environ, DISPLAY=self.display,
                        LD_LIBRARY_PATH=os.path.join(LOCAL, "usr/lib/x86_64-linux-gnu"))
        if home:
            self.env["HOME"] = home
            self.env["XDG_CONFIG_HOME"] = os.path.join(home, ".config")
        self.port = free_port()
        self.procs = []
        self.xvfb = subprocess.Popen(
            [tool("Xvfb"), self.display, "-screen", "0", "%dx%dx24" % (width, height),
             "-nolisten", "tcp"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.8)
        self.server = subprocess.Popen(
            [os.path.join(ROOT, "bin/logicbridge-server"), "--port", str(self.port),
             *server_args], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(2.5 if "--sim" not in server_args else 0.5)
        self.start_gui(gui_args)
        self.window_size(width, height)

    def start_gui(self, gui_args=()):
        self.gui = subprocess.Popen(
            [os.path.join(ROOT, "bin/logicbridge-gui"), "--port", str(self.port), *gui_args],
            env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        time.sleep(1.5)

    def stop_gui(self):
        self.xdo("search", "--name", "LogicBridge", "windowclose")
        try:
            self.gui.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.gui.terminate()

    def xdo(self, *args):
        return subprocess.run([tool("xdotool"), *map(str, args)], env=self.env,
                              capture_output=True, text=True).stdout.strip()

    def window_size(self, width, height):
        win = self.xdo("search", "--name", "LogicBridge").split("\n")[-1]
        if win:
            self.xdo("windowmove", win, 0, 0)
            self.xdo("windowsize", win, width, height)
            time.sleep(0.5)

    def move(self, x, y):
        self.xdo("mousemove", x, y)
        time.sleep(0.05)

    def click(self, x, y, button=1):
        self.xdo("mousemove", x, y, "click", button)
        time.sleep(0.25)

    def shift_click(self, x, y):
        self.xdo("mousemove", x, y, "keydown", "shift", "click", 1, "keyup", "shift")
        time.sleep(0.25)

    def drag(self, x0, y0, x1, y1, button=1):
        self.xdo("mousemove", x0, y0, "mousedown", button, "mousemove", (x0 + x1) // 2, y1,
                 "mousemove", x1, y1, "mouseup", button)
        time.sleep(0.3)

    def scroll(self, x, y, steps):
        self.xdo("mousemove", x, y, "click", "--repeat", abs(steps), "--delay", 30,
                 4 if steps > 0 else 5)
        time.sleep(0.4)

    def key(self, *keys):
        self.xdo("key", *keys)
        time.sleep(0.2)

    def type(self, text):
        self.xdo("type", "--delay", 20, text)
        time.sleep(0.2)

    def shot(self, path):
        subprocess.run(["import", "-display", self.display, "-window", "root", path],
                       check=True)

    def wait(self, seconds):
        time.sleep(seconds)

    def close(self):
        for p in (self.gui, self.server, self.xvfb):
            p.terminate()
        for p in (self.gui, self.server, self.xvfb):
            try:
                p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                p.kill()
