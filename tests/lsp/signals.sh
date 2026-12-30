#!/bin/bash
# Drive a framed trackc lsp session up to a blocked import and check what the
# server does to the process that is loading it.
#
#   tests/lsp/signals.sh EXE FIFO MODE < messages
#
# EXE is a private copy of trackc (so its processes can be told apart), FIFO a
# path some import opens and nobody writes, MODE one of:
#
#   load      a warm check is blocked loading the import; kill the server and
#             nothing may survive it
#   cold      the same for a cold (.md) check
#   deadline  kill the blocked loader with SIGTERM; the retry is blocked on
#             the same FIFO and must still publish exactly one timeout
#   release   replace the FIFO with an empty file, then let the loader finish:
#             both checks publish empty diagnostics
#
# The loader opens the FIFO for reading only once the check has started, so a
# blocking open for writing is the synchronization point: this script opens
# the write end, which succeeds only when the loader is reading, and holds it
# (keeping the loader waiting for EOF) until the mode says to let go.
set -u
LC_ALL=C
export LC_ALL

exe=$1
fifo=$2
mode=$3
case "$exe" in
    /*) ;;
    *) exe=$(cd "$(dirname "$exe")" && pwd)/$(basename "$exe") ;;
esac
case "$fifo" in
    /*) ;;
    *) fifo=$(pwd)/$fifo ;;
esac

say() { printf 'signals: %s\n' "$*" >&2; }

scratch=$(mktemp -d)
server=
writer=
cleanup() {
    if [ -n "$writer" ]; then
        : > "$scratch/writer.close"
        kill -9 "$writer" 2>/dev/null
    fi
    [ -n "$server" ] && kill -9 "$server" 2>/dev/null
    rm -rf "$scratch"
}
trap cleanup EXIT

cat > "$scratch/messages"

# The pids of every process running $exe, one per line. One `ls` over
# /proc/*/exe and one awk: a readlink per pid would be slower than the
# window the loader exists in.
pids() {
    ls -l /proc/[0-9]*/exe 2>/dev/null |
        awk -v want="$exe" '$NF == want {
            i = index($0, "/proc/")
            if (i == 0) next
            p = substr($0, i + 6)
            sub(/\/exe.*/, "", p)
            print p
        }'
}

count() { pids | wc -l | tr -d ' '; }

# wait_count N: poll for N processes of $exe, up to 4 s.
wait_count() {
    local n=0
    while [ "$n" -lt 200 ]; do
        [ "$(count)" = "$1" ] && return 0
        sleep 0.02
        n=$((n + 1))
    done
    say "waited 4s for $1 process(es) of $exe, saw $(count)"
    return 1
}

# wait_gone: poll until no process of $exe is left, up to 1 s.
wait_gone() {
    local n=0
    while [ "$n" -lt 50 ]; do
        [ "$(count)" = 0 ] && return 0
        sleep 0.02
        n=$((n + 1))
    done
    say "processes of $exe survived the server: $(pids | tr '\n' ' ')"
    return 1
}

# start_writer: open the FIFO for writing (blocking until the loader reads it)
# and hold it open until close_writer.
start_writer() {
    ( exec 9>"$fifo" || exit 1
      : > "$scratch/writer.ready"
      while [ ! -e "$scratch/writer.close" ]; do sleep 0.02; done
    ) &
    writer=$!
    local n=0
    while [ "$n" -lt 200 ]; do
        [ -e "$scratch/writer.ready" ] && return 0
        sleep 0.02
        n=$((n + 1))
    done
    say "no loader read $fifo within 4s"
    return 1
}

close_writer() {
    [ -n "$writer" ] || return 0
    : > "$scratch/writer.close"
    wait "$writer" 2>/dev/null
    writer=
}

# find_loader: the one process of $exe that is not the server, i.e. the
# zygote or the cold checker sitting in the import. Polls: the loader is
# forked just before it opens the FIFO, so a scan can be one behind.
find_loader() {
    local n=0 list
    while [ "$n" -lt 200 ]; do
        list=$(pids | grep -v -x "$server")
        [ -z "$list" ] && list=$(ps -o pid= --ppid "$server" 2>/dev/null | tr -d ' ')
        set -- $list
        case "$#" in
            0) ;;
            1) printf '%s\n' "$1"; return 0 ;;
            *) say "more than one loader: $list"; return 1 ;;
        esac
        sleep 0.02
        n=$((n + 1))
    done
    say "no loader process for $exe"
    return 1
}

# wait_pid PID [DECIS]: poll for PID to exit, up to DECIS tenths of a second.
wait_pid() {
    local n=0 max=$((${2:-20} * 5))
    while [ "$n" -lt "$max" ]; do
        kill -0 "$1" 2>/dev/null || return 0
        sleep 0.02
        n=$((n + 1))
    done
    return 1
}

limit=10
[ "$mode" = deadline ] && limit=1
TRACKC_LSP_TIMEOUT=$limit "$exe" lsp < "$scratch/messages" > "$scratch/out" 2>"$scratch/err" &
server=$!

start_writer || exit 1

case "$mode" in
    release)
        # There is no sibling timer to disarm by PID when loading finishes.
        # Replace the FIFO before the loader rereads it.
        wait_count 2 || exit 1
        rm -f "$fifo"
        : > "$fifo"
        close_writer
        wait_pid "$server" 20 || { say "the server did not exit within 2s"; exit 1; }
        kill -9 "$server" 2>/dev/null
        wait "$server" 2>/dev/null
        server=
        got=$(grep -o '"diagnostics":\[\]' "$scratch/out" | wc -l | tr -d ' ')
        [ "$got" = 2 ] || { say "want 2 empty diagnostics, got $got"; cat "$scratch/out" >&2; exit 1; }
        ;;
    deadline)
        # Kill the loading zygote. The cold retry is blocked on the same FIFO
        # and must still publish one timeout.
        loader=$(find_loader) || exit 1
        [ "$(readlink "/proc/$loader/exe" 2>/dev/null)" = "$exe" ] || { say "loader $loader is not $exe"; exit 1; }
        kill -TERM "$loader" || { say "cannot signal loader $loader"; exit 1; }
        wait_pid "$server" 20 || { say "the server did not exit within 2s"; exit 1; }
        kill -9 "$server" 2>/dev/null
        wait "$server" 2>/dev/null
        server=
        got=$(grep -o 'check timed out after 1s' "$scratch/out" | wc -l | tr -d ' ')
        [ "$got" = 1 ] || { say "want 1 timeout, got $got"; cat "$scratch/out" >&2; exit 1; }
        ;;
    load|cold)
        kill -9 "$server" 2>/dev/null
        wait "$server" 2>/dev/null
        server=
        wait_gone || exit 1
        ;;
    *)
        say "unknown mode: $mode"
        exit 1
        ;;
esac

close_writer
exit 0
