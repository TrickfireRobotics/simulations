"""Read and validate the Gazebo target registry."""

import json

from ..paths import REPO_DIR

ROBOTS_JSON = REPO_DIR / "robots.json"


def load_robots_json() -> list[dict]:
    try:
        data = json.loads(ROBOTS_JSON.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise RuntimeError(f"Could not read {ROBOTS_JSON}: {error}") from error

    if not isinstance(data, list):
        raise RuntimeError(f"Expected {ROBOTS_JSON} to contain a list of targets")

    names: set[str] = set()
    for entry in data:
        _validate_target(entry, names)

    return data


def _validate_target(entry: object, names: set[str]) -> None:
    if not isinstance(entry, dict):
        raise RuntimeError(f"Expected every target in {ROBOTS_JSON} to be an object")

    name = entry.get("name")
    if not isinstance(name, str) or not name:
        raise RuntimeError(f"Expected every target in {ROBOTS_JSON} to have a name")
    if name in names:
        raise RuntimeError(f"Duplicate target '{name}' in {ROBOTS_JSON}")
    names.add(name)

    if not isinstance(entry.get("description"), str):
        raise RuntimeError(f"Target '{name}' needs a description")

    features = entry.get("features", {})
    if not isinstance(features, dict):
        raise RuntimeError(f"Target '{name}' features must be an object")
    for feature_name, feature in features.items():
        _validate_feature(name, feature_name, feature)


def _validate_feature(target_name: str, name: object, feature: object) -> None:
    if not isinstance(name, str) or not isinstance(feature, dict):
        raise RuntimeError(f"Target '{target_name}' has an invalid feature")
    if not isinstance(feature.get("description"), str):
        raise RuntimeError(f"Feature '{target_name} {name}' needs a description")
    if "controller_ui" in feature and not isinstance(feature["controller_ui"], bool):
        raise RuntimeError(f"Feature '{target_name} {name}' controller_ui must be boolean")

    launch_args = feature.get("launch_args", {})
    if not isinstance(launch_args, dict) or any(
        not isinstance(key, str) or not isinstance(value, (str, int, float, bool))
        for key, value in launch_args.items()
    ):
        raise RuntimeError(f"Feature '{target_name} {name}' launch_args must be scalar values")
