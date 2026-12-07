"""Launch preflight: one table of what came up, what didn't, and what was skipped.

Only the display is load-bearing - the bridge to trickfire-urc, Discord presence and the
controller GUI are all optional, so they report instead of stopping the launch.
"""

from __future__ import annotations

import subprocess
from dataclasses import dataclass
from pathlib import Path

from .output import status_line, strip_ansi
from .paths import REPO_DIR

OK = "ok"
WARN = "warn"
SKIP = "skip"
FAIL = "fail"

BRIDGE_SCRIPT = REPO_DIR / ".devcontainer" / "sim-bridge.sh"

# exit codes documented in .devcontainer/sim-bridge.sh
_BRIDGE_STATES = {0: OK, 10: WARN, 11: WARN, 12: SKIP}


@dataclass(frozen=True)
class Check:
    name: str
    state: str
    detail: str


def _in_container() -> bool:
    return Path("/.dockerenv").exists() or Path("/run/.containerenv").exists()


def bridge_check(*, start: bool | None = None) -> Check:
    """Ask .devcontainer/sim-bridge.sh where the trickfire-urc bridge stands.

    Inside the container it also starts the bridge if it isn't up, since a bridge there
    dies with the container and the startup hook may not have run (a plain
    `docker compose up`, say). On a host it only reports: leaving a stray daemon behind
    on someone's machine after the sim exits is worse than one line telling them to run
    `make bridge`.
    """
    name = "urc bridge"
    if not BRIDGE_SCRIPT.is_file():
        return Check(name, SKIP, f"{BRIDGE_SCRIPT} is missing")

    if start is None:
        start = _in_container()

    try:
        result = subprocess.run(
            ["bash", str(BRIDGE_SCRIPT), "start" if start else "status", "--no-fetch"],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return Check(name, WARN, "sim-bridge.sh did not answer within 15s")
    except OSError as e:
        return Check(name, WARN, f"could not be checked ({e})")

    lines = (result.stdout + result.stderr).strip().splitlines()
    detail = lines[-1].strip() if lines else f"sim-bridge.sh exited {result.returncode}"
    return Check(name, _BRIDGE_STATES.get(result.returncode, WARN), detail)


def discord_check(*, timeout: float = 1.0) -> Check:
    from .drpc import rpc_status

    state, detail = rpc_status(timeout=timeout)
    return Check("discord rpc", state, detail)


def report(checks: list[Check], *, log_path: Path | None = None) -> None:
    """Print the table, and put a copy in the launch log so it survives the terminal."""
    width = max((len(check.name) for check in checks), default=0)
    lines = ["preflight", *(status_line(c.state, c.name, c.detail, width=width) for c in checks)]
    for line in lines:
        print(line)

    if log_path is None:
        return
    try:
        with open(log_path, "a", encoding="utf-8") as log_file:
            log_file.write("\n".join(strip_ansi(line) for line in lines) + "\n\n")
    except OSError:
        pass  # the log is a convenience, losing it must not stop a launch
