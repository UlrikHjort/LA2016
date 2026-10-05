#!/usr/bin/env bash
# Start logicbridge-server and logicbridge-gui together; stop the server
# when the GUI closes.  Installed by "make install" as "logicbridge".
#
#   ./logicbridge.sh                  the analyzer on USB
#   ./logicbridge.sh --sim            a simulated analyzer, no hardware needed
#   ./logicbridge.sh --port 5028      the server's port (default 5027)
#   ./logicbridge.sh --web 8080       also the web interface, http://localhost:8080/
#   ./logicbridge.sh --setup FILE     start the GUI with a setup
#   ./logicbridge.sh --host HOST      only the GUI, for a server on another
#                                     computer (logicbridge-server --listen 0.0.0.0)
#
# If a server is already listening on the port, the GUI just connects to
# it, and the script leaves it running.
# Copyright (C) 2026 By Ulrik Hørlyk Hjort; MIT licence, see LICENSE.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# In the source tree the programs are in bin/; installed (as "logicbridge"),
# next to this script
if [ -x "$HERE/bin/logicbridge-server" ]; then BIN="$HERE/bin"; else BIN="$HERE"; fi
SERVER="$BIN/logicbridge-server"
GUI="$BIN/logicbridge-gui"
PORT=5027
HOST=""
SERVER_ARGS=()
GUI_ARGS=()

die() { echo "logicbridge: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --sim)     SERVER_ARGS+=(--sim); shift ;;
        --port)    [ $# -ge 2 ] || die "--port needs a value"
                   PORT="$2"; shift 2 ;;
        --host)    [ $# -ge 2 ] || die "--host needs a value"
                   HOST="$2"; shift 2 ;;
        --web)     [ $# -ge 2 ] || die "--web needs a port"
                   SERVER_ARGS+=(--web "$2"); shift 2 ;;
        --setup)   [ $# -ge 2 ] || die "--setup needs a file"
                   GUI_ARGS+=(--setup "$2"); shift 2 ;;
        -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)         die "unknown argument $1 (try --help)" ;;
    esac
done

[ -x "$GUI" ] || die "build first: make"

# A server on another computer: just the GUI
if [ -n "$HOST" ]; then
    [ ${#SERVER_ARGS[@]} -eq 0 ] ||
        die "--sim and --web start a server here; with --host it runs on $HOST"
    exec "$GUI" --host "$HOST" --port "$PORT" "${GUI_ARGS[@]}"
fi

listening() { ss -ltnH "sport = :$PORT" 2>/dev/null | grep -q .; }

if listening; then
    echo "logicbridge: a server is already listening on port $PORT; connecting to it"
    exec "$GUI" --host 127.0.0.1 --port "$PORT" "${GUI_ARGS[@]}"
fi

[ -x "$SERVER" ] || die "build first: make"

LOG="$(mktemp "${TMPDIR:-/tmp}/logicbridge-server.XXXXXX.log")"
"$SERVER" --port "$PORT" "${SERVER_ARGS[@]}" >"$LOG" 2>&1 &
SERVER_PID=$!
trap 'kill "$SERVER_PID" 2>/dev/null || true; wait "$SERVER_PID" 2>/dev/null || true; rm -f "$LOG"' EXIT

# Wait for the server to listen, or to fail (the analyzer's firmware and
# bitstream may have to be loaded first: a few seconds)
for _ in $(seq 100); do
    grep -q "listening" "$LOG" && break
    kill -0 "$SERVER_PID" 2>/dev/null || { cat "$LOG" >&2; die "the server did not start; try --sim without an analyzer"; }
    sleep 0.1
done
grep -q "listening" "$LOG" || { cat "$LOG" >&2; die "the server did not start within 10 s"; }
grep "logicbridge-server " "$LOG" || true

"$GUI" --host 127.0.0.1 --port "$PORT" "${GUI_ARGS[@]}"
