"""Control panel: command building, the restricted terminal, access control, and a real pty."""

from __future__ import annotations

import asyncio
import json
import stat
import sys
from pathlib import Path

import pytest

if sys.platform == "win32":
    pytest.skip("the control panel needs a Linux pty", allow_module_level=True)

from aiohttp import ClientSession, CookieJar, WSMsgType, web

from minibox_dash import actions
from minibox_ui import commands, console
from minibox_ui.server import Panel

ROOM = commands.Room(mem_max=64 * commands.MIB, pids_max=30, host_mem_free=1024 * commands.MIB)
OPEN = commands.Room(mem_max=None, pids_max=None, host_mem_free=1024 * commands.MIB)
CID = "mb_0a1b2c"


# --------------------------------------------------------------------------- commands


def test_form_defaults_to_least_privilege() -> None:
    args = commands.run_args({"image": "alpine"}, ["alpine"])
    assert args[:4] == ["run", "-d", "--no-net", "alpine"]
    assert args[4:] == ["sh", "-c", "while :; do sleep 1; done"]


def test_full_form() -> None:
    args = commands.run_args({
        "image": "alpine", "cpu": "0.5", "mem": "64M", "pids": 30, "weight": "200",
        "network": "private", "command": "echo 'a b'",
        "volumes": [{"src": "/srv", "dst": "/data", "mode": "ro"}, {"src": "", "dst": ""},
                    {"src": "/tmp", "dst": "/t", "mode": "rw"}]}, ["alpine"])
    assert args == ["run", "-d", "--cpu", "0.5", "--mem", "64M", "--pids", "30",
                    "--cpu-weight", "200", "--net", "-v", "/srv:/data:ro", "-v", "/tmp:/t:rw",
                    "alpine", "echo", "a b"]


@pytest.mark.parametrize("form", [
    {}, {"image": "--net"}, {"image": "alpine", "network": "x"},
    {"image": "alpine", "volumes": [{"src": "srv", "dst": "/d"}]},
    {"image": "alpine", "volumes": [{"src": "/a:/etc", "dst": "/d"}]},
    {"image": "alpine", "volumes": "x"}, {"image": "alpine", "command": "'"},
])
def test_bad_forms(form: dict) -> None:
    with pytest.raises(ValueError):
        commands.run_args(form, ["alpine"])


def test_unknown_folder_mode_means_read_only() -> None:
    args = commands.run_args({"image": "a", "volumes": [{"src": "/s", "dst": "/d", "mode": "?"}]},
                             ["a"])
    assert "/s:/d:ro" in args


def test_work() -> None:
    assert commands.work_args(CID, "cpu", "3", ROOM) == ["exec", CID, "sh", "/demo/cpu_hog.sh", "3"]
    assert commands.work_args(CID, "mem", 100, ROOM)[-2:] == ["4", "100"]
    assert commands.work_args(CID, "procs-max", None, ROOM)[-1] == "/demo/fork_bomb.sh"


@pytest.mark.parametrize(("kind", "amount", "room"), [
    ("cpu", "0", ROOM), ("cpu", "1;ls", ROOM), ("procs", 9999, ROOM), ("?", 1, ROOM),
    ("mem-max", None, OPEN), ("procs-max", None, OPEN), ("mem", 600, OPEN)])
def test_work_refused(kind: str, amount: object, room: commands.Room) -> None:
    with pytest.raises(ValueError):
        commands.work_args(CID, kind, amount, room)


def test_end_never_targets_pid_1() -> None:
    assert commands.end_one_args(CID, 7) == ["exec", CID, "kill", "-9", "7"]
    for pid in (1, 0, -1, "x", None):
        with pytest.raises(ValueError):
            commands.end_one_args(CID, pid)


def test_console_parse() -> None:
    assert console.parse("sudo minibox ps -a") == console.parse("ps -a") == ["ps", "-a"]
    assert console.parse("minibox") == ["help"]
    assert console.parse("ps; reboot") == ["ps;", "reboot"]  # words, never a shell line
    assert console.parse("  ") == []
    for bad in ("__shim x", "run 'open"):
        with pytest.raises(ValueError):
            console.parse(bad)


# --------------------------------------------------------------------------- server


@pytest.fixture
def fake_cli(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    fake = tmp_path / "minibox"
    fake.write_text('#!/bin/sh\necho "$@" >>"$0.calls"\n'
                    'case "$1" in exec) echo READY; read -r x; echo "got $x"; stty size;;\n'
                    'pause) echo "minibox: error: container is exited" >&2; exit 1;;\n'
                    f'*) echo {CID};; esac\n')
    fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setattr(actions, "MINIBOX_BIN", str(fake))
    (tmp_path / "images/alpine/rootfs").mkdir(parents=True)
    (tmp_path / "containers").mkdir()
    return tmp_path


def serve(root: Path, check) -> None:
    """Start the panel on a free port and run check(session, base_url) against it."""
    async def go() -> None:
        panel = Panel(0, "secret", state_root=root)
        runner = web.AppRunner(panel.app())
        await runner.setup()
        site = web.TCPSite(runner, "127.0.0.1", 0)
        await site.start()
        port = site._server.sockets[0].getsockname()[1]
        panel.hosts = {f"127.0.0.1:{port}"}
        try:
            async with ClientSession(cookie_jar=CookieJar(unsafe=True)) as s:
                await asyncio.wait_for(check(s, f"http://127.0.0.1:{port}"), 15)
        finally:
            await runner.cleanup()
    asyncio.run(go())


def test_needs_the_key(fake_cli: Path) -> None:
    async def check(s: ClientSession, url: str) -> None:
        for path in ("/", "/api/state", "/static/app.js", "/?key=wrong", "/ws/console"):
            headers = {"Origin": url}
            assert (await s.get(url + path, headers=headers)).status == 401, path
        assert (await s.post(url + "/api/run", json={}, headers={"Origin": url})).status == 401
        assert (await s.get(url + "/?key=secret")).status == 200  # follows the redirect
        assert (await s.get(url + "/api/state")).status == 200
    serve(fake_cli, check)
    assert not (fake_cli / "minibox.calls").exists()


def test_refuses_other_sites(fake_cli: Path) -> None:
    async def check(s: ClientSession, url: str) -> None:
        await s.get(url + "/?key=secret")
        body = {"image": "alpine"}
        for headers in ({}, {"Origin": "http://evil.example"}, {"Origin": "null"}):
            assert (await s.post(url + "/api/run", json=body, headers=headers)).status == 403
            assert (await s.get(url + "/ws/console", headers=headers)).status == 403
        res = await s.get(url + "/api/state", headers={"Host": "evil.example"})
        assert res.status == 403
    serve(fake_cli, check)
    assert not (fake_cli / "minibox.calls").exists()


def test_buttons_run_the_cli(fake_cli: Path) -> None:
    async def check(s: ClientSession, url: str) -> None:
        await s.get(url + "/?key=secret")
        h = {"Origin": url}
        res = await s.post(url + "/api/run", json={"image": "alpine", "mem": "64M"}, headers=h)
        data = await res.json()
        assert data["output"] == CID
        assert data["command"].startswith("sudo minibox run -d --mem 64M --no-net alpine sh -c")
        shown = await (await s.post(url + "/api/preview", json={"image": "alpine", "mem": "64M"},
                                    headers=h)).json()
        assert shown["command"] == data["command"]
        bad = await s.post(f"{url}/api/c/{CID}/pause", json={}, headers=h)
        assert bad.status == 400 and (await bad.json())["error"] == "container is exited"
        assert (await s.post(url + "/api/c/mb_x/stop", json={}, headers=h)).status == 404
        assert (await s.post(url + "/api/run", data="[]", headers=h)).status == 400
    serve(fake_cli, check)
    calls = (fake_cli / "minibox.calls").read_text().splitlines()
    assert calls[-1] == f"pause {CID}" and len(calls) == 2


def test_shell_over_a_pty(fake_cli: Path) -> None:
    async def check(s: ClientSession, url: str) -> None:
        await s.get(url + "/?key=secret")
        out = b""
        async with s.ws_connect(f"{url}/ws/shell?id={CID}&cols=80&rows=24",
                                headers={"Origin": url}) as ws:
            sent = False
            async for msg in ws:
                if msg.type != WSMsgType.BINARY:
                    break
                out += msg.data
                if b"READY" in out and not sent:
                    sent = True
                    await ws.send_str(json.dumps({"cols": 101, "rows": 33}))
                    await ws.send_bytes(b"hello\r")
        assert b"got hello" in out and b"33 101" in out
    serve(fake_cli, check)


def test_state(fake_cli: Path) -> None:
    (fake_cli / f"containers/{CID}.json").write_text(json.dumps({
        "id": CID, "image": "alpine", "command": ["sh", "-c", "a b"], "status": "exited",
        "exit_code": 0, "isolated_net": True, "binds": [{"src": "/s", "dst": "/d", "mode": "ro"}]}))

    async def check(s: ClientSession, url: str) -> None:
        await s.get(url + "/?key=secret")
        data = await (await s.get(f"{url}/api/state?selected={CID}")).json()
        c = data["containers"][0]
        assert data["images"] == ["alpine"] and data["processes"] == []
        assert (c["network"], c["command"], c["usage"]) == ("none", "sh -c 'a b'", None)
        assert c["binds"][0]["dst"] == "/d"
    serve(fake_cli, check)
