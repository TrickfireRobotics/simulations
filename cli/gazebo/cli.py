"""Gazebo commands for the sim CLI."""

from __future__ import annotations

import argparse
import re
import shutil
import threading

from ..drpc import rpc_start
from ..output import info
from ..paths import GAZEBO_BUILD_DIR, GAZEBO_INSTALL_DIR, GAZEBO_LOG_DIR, GAZEBO_WORKSPACE_DIR
from .launch import build_and_launch, in_pixi
from .registry import load_robots_json

_SETTING_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)")
_BUILD_MODES = ("fresh", "reuse", "only")


def add_gazebo_parser(subparsers: argparse._SubParsersAction) -> None:
    parser = subparsers.add_parser("gazebo", help="Gazebo and ROS 2 simulations")
    commands = parser.add_subparsers(dest="gazebo_command", required=True)

    clean_parser = commands.add_parser("clean", help="Delete Gazebo build artifacts")
    clean_parser.set_defaults(handler=_clean)

    for target in load_robots_json():
        _add_target_parser(commands, target)


def _add_target_parser(commands: argparse._SubParsersAction, target: dict) -> None:
    features = target.get("features", {})
    parser = commands.add_parser(
        target["name"],
        help=target["description"],
        description=target["description"],
        epilog=_feature_help(features),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "features",
        nargs="*",
        choices=features,
        metavar="FEATURE",
        help="Named features to enable; combine as needed",
    )
    parser.add_argument(
        "--build",
        choices=_BUILD_MODES,
        default="fresh",
        help="fresh rebuilds before launch, reuse skips the build, only builds without launching",
    )
    parser.add_argument(
        "--set",
        action="append",
        default=[],
        metavar="NAME=VALUE",
        help="Override a ROS launch setting; may be repeated",
    )
    parser.set_defaults(handler=_launch, target=target)


def _feature_help(features: dict) -> str:
    if not features:
        return ""
    width = max(len(name) for name in features) + 2
    rows = ["features:"]
    rows.extend(f"  {name:<{width}}{config['description']}" for name, config in features.items())
    return "\n".join(rows)


def _launch(args: argparse.Namespace) -> None:
    controller_ui, launch_args = _resolve_options(args.target, args.features, args.set)
    robot_name = args.target["name"]

    threading.Thread(
        target=rpc_start,
        kwargs={"is_docker": not in_pixi(), "robot_name": robot_name},
        daemon=True,
    ).start()
    build_and_launch(
        robot_name,
        build_only=args.build == "only",
        no_build=args.build == "reuse",
        controller_gui=controller_ui,
        launch_args=launch_args,
    )


def _resolve_options(
    target: dict, selected: list[str], settings: list[str]
) -> tuple[bool, list[str]]:
    controller_ui = False
    launch_values: dict[str, str] = {}

    for name in selected:
        feature = target["features"][name]
        controller_ui = controller_ui or feature.get("controller_ui", False)
        for key, value in feature.get("launch_args", {}).items():
            launch_values[key] = _launch_value(value)

    for setting in settings:
        match = _SETTING_RE.fullmatch(setting)
        if not match:
            raise ValueError(f"Expected --set NAME=VALUE, got '{setting}'")
        launch_values[match.group(1)] = match.group(2)

    return controller_ui, [f"{name}:={value}" for name, value in launch_values.items()]


def _launch_value(value: object) -> str:
    if isinstance(value, bool):
        return str(value).lower()
    return str(value)


def _clean(_args: argparse.Namespace) -> None:
    for path in (GAZEBO_BUILD_DIR, GAZEBO_INSTALL_DIR, GAZEBO_LOG_DIR):
        if path.exists():
            info(f"Removing {path.relative_to(GAZEBO_WORKSPACE_DIR)}/...")
            shutil.rmtree(path)
    info("Cleaned")
