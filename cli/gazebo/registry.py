"""Read the temporary robots.json runtime target registry."""

import json

from ..paths import REPO_DIR

ROBOTS_JSON = REPO_DIR / "robots.json"


def load_robots_json() -> list[dict]:
    try:
        data = json.loads(ROBOTS_JSON.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise RuntimeError(f"Could not read {ROBOTS_JSON}: {error}") from error

    if not isinstance(data, list) or any(
        not isinstance(entry, dict) or not isinstance(entry.get("name"), str) for entry in data
    ):
        raise RuntimeError(f"Expected {ROBOTS_JSON} to contain a list of named targets")

    return data
