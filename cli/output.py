import os
import re
import sys
from collections.abc import Callable
from typing import NoReturn

_ANSI_RE = re.compile(r"\x1B\[[0-9;]*[mK]")

try:
    _is_tty = os.isatty(sys.stdout.fileno())
except Exception:  # noqa: BLE001 - fall back to non-tty output
    _is_tty = False
if _is_tty:
    _B = "\033[1m"  # bold
    _G = "\033[1;32m"  # green
    _Y = "\033[1;33m"  # yellow
    _R = "\033[1;31m"  # red
    _P = "\033[1;35m"  # purple
    _D = "\033[2m"  # dim
    _X = "\033[0m"  # reset
    _TTY = True
else:
    _B = _G = _Y = _R = _P = _D = _X = ""
    _TTY = False


def strip_ansi(text: str) -> str:
    return _ANSI_RE.sub("", text)


def status_line(state: str, name: str, detail: str, *, width: int = 12) -> str:
    """One row of the launch preflight table, see cli/preflight.py"""
    color = {"ok": _G, "warn": _Y, "skip": _D, "fail": _R}.get(state, "")
    return f"  {color}{state:<4}{_X}  {name:<{width}}  {_D}{detail}{_X}"


def info(msg: str) -> None:
    print(f"{_B}[INFO]{_X}  {msg}")


def warn(msg: str) -> None:
    print(f"{_Y}[WARN]{_X}  {msg}", file=sys.stderr)


def die(msg: str) -> NoReturn:
    print(f"\n{_R}[FATAL]{_X}  {msg}\n", file=sys.stderr)
    sys.exit(1)


def run_step(label: str, fn: Callable[[], None]) -> None:
    print(f"{_P}[STEP]{_X} {label}")
    if _TTY:
        print("\0337", end="", flush=True)
    try:
        fn()
        if _TTY:
            print("\0338\033[J", end="", flush=True)
    except KeyboardInterrupt:
        sys.exit(130)
    except Exception:
        print(f"\n{_R}[FATAL]{_X}  {label} - failed\n", file=sys.stderr)
        raise
