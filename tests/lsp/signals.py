"""Drive a framed session up to a blocked import using a private trackc copy."""

import errno
import os
from pathlib import Path
import signal
import subprocess
import sys
import time


def connect(fifo):
    # A nonblocking writer can open only once the loader is reading.
    # Hold the writer open so the loader waits for EOF until we are done.
    end = time.monotonic() + 4
    while True:
        try:
            return os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
        except OSError as exc:
            if exc.errno != errno.ENXIO or time.monotonic() >= end:
                raise
            time.sleep(0.01)


def running(exe):
    for proc in Path("/proc").glob("[0-9]*"):
        try:
            if os.readlink(proc / "exe") == exe:
                yield int(proc.name)
        except OSError:
            pass


def check(exe, fifo, mode):
    limit = "1" if mode == "deadline" else "10"
    env = dict(os.environ, TRACKC_LSP_TIMEOUT=limit)
    server = subprocess.Popen([exe, "lsp"], stdout=subprocess.PIPE, env=env)
    writer = None
    try:
        writer = connect(fifo)
        if mode == "release":
            # There is no sibling timer to disarm by PID when loading
            # finishes. Replace the FIFO before the loader rereads it.
            assert len(list(running(exe))) == 2  # server and loader
            os.unlink(fifo)
            Path(fifo).touch()
            os.close(writer)
            writer = None
            out, _ = server.communicate(timeout=2)
            assert out.count(b'"diagnostics":[]') == 2, out
        elif mode == "deadline":
            # Kill the loading zygote. The cold retry is blocked on the
            # same FIFO and must still publish one timeout.
            loader, = set(running(exe)) - {server.pid}
            handle = os.pidfd_open(loader)
            try:
                assert os.readlink(f"/proc/{loader}/exe") == exe
                signal.pidfd_send_signal(handle, signal.SIGTERM)
            finally:
                os.close(handle)
            out, _ = server.communicate(timeout=2)
            assert out.count(b"check timed out after 1s") == 1, out
        else:
            start = time.monotonic()
            server.kill()
            server.communicate(timeout=0.5)  # includes EOF on LSP stdout
            while time.monotonic() - start < 1 and any(running(exe)):
                time.sleep(0.01)
            assert not list(running(exe)), "surviving LSP helper"
    finally:
        if writer is not None:
            os.close(writer)
        server.kill()
        server.wait()


check(*sys.argv[1:])
