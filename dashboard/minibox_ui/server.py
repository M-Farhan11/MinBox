"""The control panel's web server: `sudo minibox-ui`.

  GET  /api/state                    what the page shows (same collectors as minibox-dash)
  POST /api/...                      one button = one `minibox` command
  GET  /ws/{console,monitor,shell}   terminals (terminal.py)

It runs as root and can start containers, so access is limited three ways:
  - it listens on 127.0.0.1 only, never on the network;
  - every request needs the random key from the link printed at start (kept in a cookie);
  - Host and Origin must be our own address, so another website open in the same browser can
    neither post to it (CSRF) nor reach it through a domain it controls (DNS rebinding).
"""

from __future__ import annotations

import argparse
import asyncio
import logging
import os
import re
import secrets
import shlex
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any

from aiohttp import web

from minibox_dash import actions
from minibox_dash import collectors as col
from minibox_dash.model import Monitor, Row

from . import commands, terminal

STATIC = Path(__file__).parent / "static"
ID = re.compile(r"mb_[0-9a-f]{6}")
STOP_TIMEOUT = 5  # seconds between SIGTERM and SIGKILL, as in minibox-dash
LOG_TAIL = 64 * 1024
CSP = ("default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; "
       "frame-ancestors 'none'; base-uri 'none'; form-action 'self'")

log = logging.getLogger("minibox-ui")


def _mem_available(proc_root: Path) -> int:
    for line in (proc_root / "meminfo").read_text().splitlines():
        if line.startswith("MemAvailable:"):
            return int(line.split()[1]) * 1024
    return 0


def _error(message: str, status: int = 400) -> web.Response:
    return web.json_response({"error": message}, status=status)


class Panel:
    def __init__(self, port: int, token: str, state_root: Path = col.STATE_ROOT,
                 proc_root: Path = col.PROC_ROOT) -> None:
        self.port, self.token = port, token
        self.state_root, self.proc_root = state_root, proc_root
        self.monitor = Monitor(state_root)
        self.rows: list[Row] = []
        self.cookie = f"minibox_ui_{port}"  # cookies are shared between ports of one host
        self.hosts = {f"127.0.0.1:{port}", f"localhost:{port}"}
        self.background: set[asyncio.Task[Any]] = set()

    def app(self) -> web.Application:
        app = web.Application(middlewares=[self.guard], client_max_size=64 * 1024)
        app.add_routes([
            web.get("/", self.index),
            web.get("/api/state", self.state),
            web.post("/api/preview", self.preview),
            web.post("/api/run", self.run),
            web.post("/api/c/{id}/work", self.work),
            web.post("/api/c/{id}/end", self.end),
            web.post("/api/c/{id}/{verb:stop|pause|resume|remove|ack}", self.action),
            web.get("/api/c/{id}/logs", self.logs),
            web.get("/api/c/{id}/explain", self.explain),
            web.get("/ws/{kind:console|monitor|shell}", self.terminal),
            web.static("/static", STATIC),
        ])
        app.cleanup_ctx.append(self._poll_loop)
        return app

    # ----------------------------------------------------------------- access

    @web.middleware
    async def guard(self, req: web.Request, handler: Any) -> web.StreamResponse:
        if req.host not in self.hosts:
            return _error("Unknown host.", 403)
        needs_origin = req.method != "GET" or req.path.startswith("/ws/")
        if needs_origin and req.headers.get("Origin") != f"http://{req.host}":
            return _error("Request from another site.", 403)
        if req.path == "/" and "key" in req.query:
            if not self._is_token(req.query["key"]):
                return self._locked()
            res = web.Response(status=302, headers={"Location": "/"})  # drops the key from the URL
            res.set_cookie(self.cookie, self.token, httponly=True, samesite="Strict", path="/")
            return res
        if not self._is_token(req.cookies.get(self.cookie, "")):
            return self._locked() if req.path == "/" else _error(
                "This page belongs to an earlier run of minibox-ui. Open the new link.", 401)
        res = await handler(req)
        if not res.prepared:
            res.headers.update({"Content-Security-Policy": CSP, "Cache-Control": "no-cache",
                                "X-Content-Type-Options": "nosniff",
                                "Referrer-Policy": "no-referrer"})
        return res

    def _is_token(self, value: str) -> bool:
        return secrets.compare_digest(value.encode(), self.token.encode())

    @staticmethod
    def _locked() -> web.Response:
        return web.Response(status=401, text="MiniBox: open the link that `sudo minibox-ui` "
                                             "printed in the terminal. It contains the key.")

    # ----------------------------------------------------------------- reading

    async def _poll_loop(self, _: web.Application) -> Any:
        async def loop() -> None:
            while True:
                try:
                    self.rows = self.monitor.poll()
                except Exception:  # one unreadable file must not end the live view
                    log.exception("refresh failed")
                await asyncio.sleep(1)
        task = asyncio.create_task(loop())
        yield
        for t in (task, *self.background):
            t.cancel()

    async def index(self, _: web.Request) -> web.StreamResponse:
        return web.FileResponse(STATIC / "index.html")

    def _find(self, cid: str | None) -> Row | None:
        return next((r for r in self.rows if r.info.id == cid), None)

    @staticmethod
    def _describe(r: Row) -> dict[str, Any]:
        c, u = r.info, r.usage
        return {
            "id": c.id, "image": c.image, "command": shlex.join(c.command),
            "status": r.state_label, "live": c.live, "created": c.created_at,
            "exit_code": c.exit_code, "trip": r.trip, "limits": c.limits,
            "network": "private" if c.net else "none" if c.isolated_net else "host",
            "ip": c.net.get("ip") if c.net else None, "binds": c.binds,
            "usage": None if u is None else {
                "cpu": r.cpu_pct, "cpu_max": u.cpu_limit_pct, "throttled": u.nr_throttled,
                "mem": u.mem_current, "mem_max": u.mem_max,
                "pids": u.pids_current, "pids_max": u.pids_max, "refused": u.pids_rejected},
        }

    async def state(self, req: web.Request) -> web.Response:
        out: dict[str, Any] = {
            "host": {"name": os.uname().nodename, "cpus": os.cpu_count() or 1,
                     "mem_free": _mem_available(self.proc_root)},
            "images": col.list_images(self.state_root),
            "containers": [self._describe(r) for r in reversed(self.rows)],  # newest first
            "processes": [],
        }
        row = self._find(req.query.get("selected"))
        if row is not None and row.info.live:
            tree = col.process_tree(col.read_processes(row.info.cgroup, self.proc_root))
            out["processes"] = [
                {"pid": p.host_pid, "inner": p.inner_pid, "state": p.state, "depth": depth,
                 "command": p.cmdline or p.name, "rss": p.rss} for depth, p in tree]
        return web.json_response(out)

    # ----------------------------------------------------------------- changing (via the CLI)

    @staticmethod
    async def _json(req: web.Request) -> dict[str, Any]:
        try:
            body = await req.json()
        except ValueError:
            body = None
        if not isinstance(body, dict):
            raise web.HTTPBadRequest(text='{"error": "Bad request."}',
                                     content_type="application/json")
        return body

    @staticmethod
    def _id(req: web.Request) -> str:
        cid = req.match_info.get("id") or req.query.get("id", "")
        if not ID.fullmatch(cid):
            raise web.HTTPNotFound(text='{"error": "No such container."}',
                                   content_type="application/json")
        return cid

    async def _cli(self, args: list[str], cid: str | None = None) -> web.Response:
        res = await asyncio.to_thread(actions.run_cli, args, self.state_root)
        if not res.ok:
            return _error(self._why(cid, res.error))
        self.rows = self.monitor.poll()  # the page's next read already shows the change
        return web.json_response({"command": commands.display(args), "output": res.output})

    async def preview(self, req: web.Request) -> web.Response:
        try:
            args = commands.run_args(await self._json(req), col.list_images(self.state_root))
        except ValueError as e:
            return _error(str(e))
        return web.json_response({"command": commands.display(args)})

    async def run(self, req: web.Request) -> web.Response:
        try:
            args = commands.run_args(await self._json(req), col.list_images(self.state_root))
        except ValueError as e:
            return _error(str(e))
        return await self._cli(args)

    async def action(self, req: web.Request) -> web.Response:
        cid, verb = self._id(req), req.match_info["verb"]
        if verb == "ack":
            if row := self._find(cid):
                self.monitor.acknowledge(row)
            return web.json_response({})
        return await self._cli({
            "stop": ["stop", "-t", str(STOP_TIMEOUT), cid],
            "pause": ["pause", cid], "resume": ["resume", cid],
            "remove": ["rm", "-f", cid]}[verb])

    async def work(self, req: web.Request) -> web.Response:
        """Start work inside a container and leave it running. The process belongs to the
        container's cgroup, so its limits apply and stopping the container ends it."""
        cid, body = self._id(req), await self._json(req)
        row = self._find(cid)
        if row is None or row.usage is None:
            return _error("The container is not running.")
        room = commands.Room(row.usage.mem_max, row.usage.pids_max,
                             _mem_available(self.proc_root))
        try:
            args = commands.work_args(cid, str(body.get("kind")), body.get("amount"), room)
        except ValueError as e:
            return _error(str(e))
        proc = await asyncio.create_subprocess_exec(
            actions.MINIBOX_BIN, *args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE, env=actions.cli_env(self.state_root), start_new_session=True)
        task = asyncio.create_task(proc.communicate())  # reaps it whenever it ends
        self.background.add(task)
        task.add_done_callback(self.background.discard)
        # Work that cannot start fails at once; anything still alive after this is running.
        done, _ = await asyncio.wait({task}, timeout=1.0)
        if done and proc.returncode not in (0, 137):  # 137: killed at a limit, as asked
            stderr = task.result()[1].decode(errors="replace")
            return _error(self._why(cid, actions.error_text(stderr, proc.returncode or 0)))
        return web.json_response({"command": commands.display(args)})

    async def end(self, req: web.Request) -> web.Response:
        cid, body = self._id(req), await self._json(req)
        try:
            args = (commands.end_one_args(cid, body["pid"]) if "pid" in body
                    else commands.end_all_args(cid))
        except ValueError as e:
            return _error(str(e))
        return await self._cli(args, cid)

    def _why(self, cid: str | None, error: str) -> str:
        """fork() refused inside a full container: say so, instead of 'Resource temporarily
        unavailable'. Even `kill` needs a new process there."""
        row = self._find(cid)
        if "fork" in error and row and row.usage and row.usage.pids_max:
            return (f"The container is at its limit of {row.usage.pids_max} processes, so nothing "
                    "new can start in it, not even a kill command. Stop the container instead.")
        return error

    # ----------------------------------------------------------------- text and terminals

    async def logs(self, req: web.Request) -> web.Response:
        path = self.state_root / "logs" / f"{self._id(req)}.log"
        try:
            with path.open("rb") as f:
                size = f.seek(0, os.SEEK_END)
                f.seek(max(0, size - LOG_TAIL))
                text = f.read().decode(errors="replace")
        except OSError:
            text = ""
        return web.json_response({"text": text})

    async def explain(self, req: web.Request) -> web.Response:
        args = ["explain", self._id(req)]
        res = await asyncio.to_thread(actions.run_cli, args, self.state_root)
        return web.json_response({"text": res.output}) if res.ok else _error(res.error)

    async def terminal(self, req: web.Request) -> web.StreamResponse:
        kind = req.match_info["kind"]
        if kind == "shell":
            argv = [actions.MINIBOX_BIN, "exec", self._id(req), "/bin/sh"]
        elif kind == "monitor":
            argv = [sys.executable, "-m", "minibox_dash.app"]
        else:
            argv = [sys.executable, "-m", "minibox_ui.console"]
        try:
            cols, rows = int(req.query.get("cols", 80)), int(req.query.get("rows", 24))
        except ValueError:
            return _error("Bad size.")
        ws = web.WebSocketResponse(heartbeat=30, max_msg_size=1024 * 1024)
        await ws.prepare(req)
        await terminal.serve(ws, argv, actions.cli_env(self.state_root), cols, rows)
        await ws.close()
        return ws


# --------------------------------------------------------------------------- start


def open_browser(url: str) -> None:
    """Open the page as the desktop user: a browser should not run as root."""
    user = os.environ.get("SUDO_USER")
    # WSL: use the Windows browser. By full path, because sudo drops the Windows PATH entries.
    windows = "/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe"
    if "microsoft" in os.uname().release.lower() and os.path.exists(windows):
        cmd = [windows, "-NoProfile", "-Command", f"Start-Process '{url}'"]
    elif user and shutil.which("xdg-open"):
        cmd = ["runuser", "-u", user, "--", "xdg-open", url]
    else:
        return
    try:
        subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError:
        pass  # the link is printed anyway


def main() -> None:
    p = argparse.ArgumentParser(prog="minibox-ui", description="MiniBox control panel")
    p.add_argument("--port", type=int, default=8090)
    p.add_argument("--no-open", action="store_true", help="only print the link")
    opts = p.parse_args()
    if os.geteuid() != 0:
        sys.exit("minibox-ui: containers need root, run: sudo minibox-ui")

    token = secrets.token_urlsafe(24)
    url = f"http://127.0.0.1:{opts.port}/?key={token}"

    def started(*_: Any) -> None:  # called once the port is really ours
        print(f"\n  MiniBox control panel\n\n  {url}\n\n"
              "  The link works on this computer only. Ctrl-C ends the panel;\n"
              "  containers keep running.\n", flush=True)
        if not opts.no_open:
            open_browser(url)

    async def announce(_: web.Application) -> None:
        asyncio.get_running_loop().call_later(0.5, started)

    app = Panel(opts.port, token).app()
    app.on_startup.append(announce)
    try:
        web.run_app(app, host="127.0.0.1", port=opts.port, print=None, access_log=None,
                    shutdown_timeout=2)
    except OSError as e:
        sys.exit(f"minibox-ui: cannot use port {opts.port} ({e.strerror}). Try: --port 8091")


if __name__ == "__main__":
    main()
