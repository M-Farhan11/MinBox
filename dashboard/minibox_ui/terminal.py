"""Terminals in the browser: a pseudo-terminal on this side, a WebSocket to the page.

OS concept: a pty is a pair of devices. The program gets the slave end and cannot tell it from a
real terminal (line editing, Ctrl-C, window size); whoever holds the master end plays the part of
the screen and keyboard. Here that is the browser.
"""

from __future__ import annotations

import asyncio
import errno
import fcntl
import json
import os
import pty
import signal
import struct
import subprocess
import termios

from aiohttp import WSMsgType, web


def _resize(fd: int, cols: int, rows: int) -> None:
    # The kernel stores the size in the tty and sends SIGWINCH to the foreground program.
    cols, rows = min(max(cols, 2), 1000), min(max(rows, 2), 1000)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))


async def _readable(fd: int) -> None:
    loop = asyncio.get_running_loop()
    ready: asyncio.Future[None] = loop.create_future()
    loop.add_reader(fd, lambda: ready.done() or ready.set_result(None))
    try:
        await ready
    finally:
        loop.remove_reader(fd)


async def _write(fd: int, data: bytes) -> None:
    while data:
        try:
            data = data[os.write(fd, data):]
        except BlockingIOError:  # the program is not reading its input: wait, don't block the UI
            await asyncio.sleep(0.02)


async def _output(fd: int, ws: web.WebSocketResponse) -> None:
    while True:
        await _readable(fd)
        try:
            data = os.read(fd, 65536)
        except BlockingIOError:
            continue
        except OSError as e:
            if e.errno == errno.EIO:  # every slave end is closed: the program is gone
                break
            raise
        if not data:
            break
        await ws.send_bytes(data)  # waits when the browser is slow, which slows the program too


async def _input(fd: int, ws: web.WebSocketResponse) -> None:
    async for msg in ws:
        if msg.type == WSMsgType.BINARY:  # keystrokes
            await _write(fd, msg.data)
        elif msg.type == WSMsgType.TEXT:  # window size
            try:
                size = json.loads(msg.data)
                _resize(fd, int(size["cols"]), int(size["rows"]))
            except (ValueError, KeyError, TypeError):
                continue


async def serve(ws: web.WebSocketResponse, argv: list[str], env: dict[str, str],
                cols: int, rows: int) -> None:
    """Run argv on a new pty and connect it to ws until either side ends."""
    master, slave = pty.openpty()
    proc: subprocess.Popen[bytes] | None = None
    tasks: list[asyncio.Task[None]] = []
    try:
        _resize(master, cols, rows)
        # setsid -c: new session with this pty as its controlling terminal, so that Ctrl-C, Ctrl-Z
        # and SIGHUP reach the program, and never the server.
        proc = subprocess.Popen(
            ["setsid", "-c", *argv], stdin=slave, stdout=slave, stderr=slave,
            env={**env, "TERM": "xterm-256color", "COLORTERM": "truecolor"})
        os.close(slave)
        slave = -1
        os.set_blocking(master, False)
        tasks = [asyncio.create_task(_output(master, ws)), asyncio.create_task(_input(master, ws))]
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        for t in tasks:
            t.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        if slave >= 0:
            os.close(slave)
        os.close(master)  # closing the master hangs up the line: the kernel sends SIGHUP
        if proc is not None:
            await _reap(proc)


async def _reap(proc: subprocess.Popen[bytes]) -> None:
    """Collect the program; one that ignores the hang-up is killed after a second."""
    for sig in (signal.SIGHUP, signal.SIGKILL):
        for _ in range(20):
            if proc.poll() is not None:
                return
            await asyncio.sleep(0.05)
        try:
            os.killpg(proc.pid, sig)
        except ProcessLookupError:
            pass
    await asyncio.to_thread(proc.wait)
