"""Main CLI entry point for the sim command"""

import argparse
import re
import shutil
import sys
import threading

from .chrono import chrono
from .drpc import rpc_start
from .output import die, info
from .paths import GAZEBO_BUILD_DIR, GAZEBO_INSTALL_DIR, GAZEBO_LOG_DIR, GAZEBO_WORKSPACE_DIR

_GAZEBO_SUBCOMMANDS = frozenset({"clean", "create", "update"})
_LAUNCH_ARG_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*:=.*")


def _build_gazebo_parser(subparsers: argparse._SubParsersAction) -> argparse.ArgumentParser:
    gazebo = subparsers.add_parser("gazebo", help="Gazebo + ROS2 robot simulation")
    gsubs = gazebo.add_subparsers(dest="command")

    gsubs.add_parser("clean", help="Delete Gazebo build artifacts")
    return gazebo


def _build_chrono_parser(subparsers: argparse._SubParsersAction) -> tuple:
    chrono = subparsers.add_parser("chrono", help="chrono simulation (Chrono SCM)")
    wsubs = chrono.add_subparsers(dest="command")

    run_p = wsubs.add_parser("run", help="Run a chrono simulation")
    run_p.add_argument(
        "wheel",
        nargs="?",
        default=None,
        help="Wheel to use (default: lugged). See 'sim chrono wheels' for options",
    )

    wsubs.add_parser("clean", help="Clean chrono build files")
    wsubs.add_parser("wheels", help="List available wheels for 'sim chrono run <wheel>'")
    return chrono, wsubs


def main() -> None:
    # Pre-route "sim gazebo <robot> [flags]" before argparse sees it,
    # since argparse subparsers always claim positionals before other handlers.
    if (
        len(sys.argv) >= 3
        and sys.argv[1] == "gazebo"
        and sys.argv[2] not in _GAZEBO_SUBCOMMANDS
        and not sys.argv[2].startswith("-")
    ):
        try:
            _launch_gazebo(sys.argv[2], sys.argv[3:])
        except KeyboardInterrupt:
            sys.exit(130)
        except Exception as e:  # noqa: BLE001 - top-level handler, report and exit
            die(str(e))
        return

    parser = argparse.ArgumentParser(
        prog="sim",
        description="TrickFire simulation launcher",
    )
    subparsers = parser.add_subparsers(dest="sim")

    gazebo_parser = _build_gazebo_parser(subparsers)
    chrono_parser, _chrono_subs = _build_chrono_parser(subparsers)

    args = parser.parse_args()

    try:
        if args.sim == "gazebo":
            if not args.command:
                gazebo_parser.print_help()
                return
            _dispatch_gazebo(args)

        elif args.sim == "chrono":
            if not args.command:
                chrono_parser.print_help()
                return
            _dispath_chrono(args)
        else:
            parser.print_help()
    except KeyboardInterrupt:
        sys.exit(130)
    except Exception as e:  # noqa: BLE001 - top-level handler, report and exit
        die(str(e))


def _launch_gazebo(robot: str, remaining: list[str]) -> None:
    p = argparse.ArgumentParser(prog="sim gazebo")
    p.add_argument("--build-only", action="store_true")
    p.add_argument("--no-build", action="store_true")
    p.add_argument(
        "-lq",
        "--local-qgc",
        action="store_true",
        help="Don't launch QGroundControl in-container (drone only) - use your own local one",
    )
    p.add_argument(
        "-c",
        "--controller",
        "--controller-ui",
        dest="controller_ui",
        action=argparse.BooleanOptionalAction,
        default=False,
        help="Open a keyboard-to-gamepad GUI alongside the simulation "
        "(WASD/arrows/Q,E -> virtual gamepad)",
    )
    p.add_argument(
        "--ttt",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="Spawn the TTT task model (Viator only, default: false)",
    )
    p.add_argument(
        "--ar-tags",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="Spawn 3 ArUco test tags for ar_tag_detection (Viator only, default: false)",
    )
    p.add_argument(
        "--follow-rover",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="Make the Gazebo camera follow the rover (Viator only, default: true)",
    )
    p.add_argument(
        "--joint-gui",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="Open the arm joint control GUI (Viator and arm only, default: false)",
    )
    p.add_argument(
        "launch_args",
        nargs="*",
        metavar="name:=value",
        help="ROS launch arguments passed through to the selected launch file",
    )
    args = p.parse_args(remaining)
    for launch_arg in args.launch_args:
        if not _LAUNCH_ARG_RE.fullmatch(launch_arg):
            p.error(f"expected a name:=value launch argument, got '{launch_arg}'")

    launch_flags = {
        "ttt": args.ttt,
        "ar_tags": args.ar_tags,
        "follow_rover": args.follow_rover,
        "joint_gui": args.joint_gui,
    }
    flag_targets = {
        "ttt": {"viator"},
        "ar_tags": {"viator"},
        "follow_rover": {"viator"},
        "joint_gui": {"viator", "arm"},
    }
    selected_launch_flags = {
        name: value for name, value in launch_flags.items() if value is not None
    }
    for name in selected_launch_flags:
        if robot not in flag_targets[name]:
            targets = " or ".join(sorted(flag_targets[name]))
            p.error(f"--{name.replace('_', '-')} can only be used with the {targets} target")

    for name in selected_launch_flags:
        if any(launch_arg.startswith(f"{name}:=") for launch_arg in args.launch_args):
            p.error(f"use either --{name.replace('_', '-')} or {name}:=value, not both")

    flag_launch_args = [
        f"{name}:={'true' if value else 'false'}" for name, value in selected_launch_flags.items()
    ]

    from .gazebo.launch import build_and_launch, in_pixi

    threading.Thread(
        target=rpc_start,
        kwargs={"is_docker": not in_pixi(), "robot_name": robot},
        daemon=True,
    ).start()
    build_and_launch(
        robot,
        build_only=args.build_only,
        no_build=args.no_build,
        local_qgc=args.local_qgc,
        controller_gui=args.controller_ui,
        launch_args=[*flag_launch_args, *args.launch_args],
    )


def _dispath_chrono(args) -> None:
    if args.command == "run":
        chrono.run(args.wheel)
    elif args.command == "clean":
        chrono.clean()
    elif args.command == "wheels":
        for name in chrono.list_wheels():
            print(name)


def _dispatch_gazebo(args) -> None:
    if args.command == "clean":
        for path in (GAZEBO_BUILD_DIR, GAZEBO_INSTALL_DIR, GAZEBO_LOG_DIR):
            if path.exists():
                info(f"Removing {path.relative_to(GAZEBO_WORKSPACE_DIR)}/...")
                shutil.rmtree(path)
        info("Cleaned")


if __name__ == "__main__":
    main()
