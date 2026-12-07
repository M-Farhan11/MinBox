"""The CLI bridge: argument building and running a (fake) minibox binary."""

from __future__ import annotations

import os
import stat
from pathlib import Path

import pytest

from minibox_dash import actions


def test_run_args_full_form() -> None:
    args = actions.run_args("alpine", "sh -c 'echo hi; sleep 1'", " 0.5 ", "64M", "", net=True)
    assert args == ["run", "-d", "--cpu", "0.5", "--mem", "64M", "--net",
                    "alpine", "sh", "-c", "echo hi; sleep 1"]


def test_run_args_defaults_and_errors() -> None:
    assert actions.run_args("alpine", "") == ["run", "-d", "alpine"]  # CLI default: /bin/sh
    with pytest.raises(ValueError, match="image"):
        actions.run_args("", "sh")
    with pytest.raises(ValueError, match="command"):
        actions.run_args("alpine", "sh -c 'unclosed")


def test_presets_are_valid_commands() -> None:
    for _, command, limits in actions.PRESETS:
        assert actions.run_args("alpine", command, **limits)[-1]


@pytest.mark.skipif(os.name == "nt", reason="runs a shell script")
def test_run_cli_success_and_error(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    fake = tmp_path / "minibox"
    fake.write_text('#!/bin/sh\n'
                    'if [ "$1" = ok ]; then echo "mb_123abc $MINIBOX_ROOT"; exit 0; fi\n'
                    'echo "minibox: warning: something" >&2\n'
                    'echo "minibox: error: container mb_1 is exited" >&2; exit 1\n')
    fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setattr(actions, "MINIBOX_BIN", str(fake))

    ok = actions.run_cli(["ok"], tmp_path / "state")
    assert ok.ok and ok.output == f"mb_123abc {tmp_path / 'state'}"

    bad = actions.run_cli(["stop", "mb_1"], tmp_path)
    assert not bad.ok and bad.error == "container mb_1 is exited"


def test_run_cli_missing_binary(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(actions, "MINIBOX_BIN", str(tmp_path / "nope"))
    res = actions.run_cli(["ps"], tmp_path)
    assert not res.ok and "not found" in res.error
