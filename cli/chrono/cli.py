"""Chrono commands for the sim CLI."""

import argparse

from . import chrono


def add_chrono_parser(subparsers: argparse._SubParsersAction) -> None:
    parser = subparsers.add_parser("chrono", help="Chrono SCM simulations")
    commands = parser.add_subparsers(dest="chrono_command", required=True)

    run_parser = commands.add_parser("run", help="Run a Chrono simulation")
    run_parser.add_argument(
        "wheel",
        nargs="?",
        default=None,
        help="Wheel to use (default: lugged)",
    )
    run_parser.set_defaults(handler=_run)

    clean_parser = commands.add_parser("clean", help="Clean Chrono build files")
    clean_parser.set_defaults(handler=lambda _args: chrono.clean())

    wheels_parser = commands.add_parser("wheels", help="List available wheels")
    wheels_parser.set_defaults(handler=_list_wheels)


def _run(args: argparse.Namespace) -> None:
    chrono.run(args.wheel)


def _list_wheels(_args: argparse.Namespace) -> None:
    for name in chrono.list_wheels():
        print(name)
